---
section: Fixed
---

## en

- Linux: the built-in `@edit` command no longer writes itself into your saved commands — it stays out of `config.json` and out of Settings' command list, while remaining available in the command list; a copy saved by an earlier version is cleaned up, and a command you wrote yourself is left alone.
- Linux: running `@stats` or `@settings` while the Settings window is already open now brings that window to the front on the right page instead of doing nothing.
- Linux: Ctrl+Alt+W in Settings no longer deletes a word and Ctrl+Alt+Q no longer quits — only plain Ctrl+W and Ctrl+Q do.
- Linux: a field whose language is French, Korean, or another language now names that language in the "tap Shift" hint instead of calling it English.
- Linux: if the keyring does not answer during the first-run check, it is no longer asked again right away, so the unlock prompt does not pop up repeatedly.
- Linux: a space is added after words like `café` and `well-known` when they are completed, the `@edit` summary reads correctly in both interface languages, and Ctrl+W deletes the previous word in the command editor too.
- Linux: an invalid custom command name is now flagged as soon as the editor opens, and the personal dictionary's wording matches its immediate redeploy.

## zh-CN

- Linux：内置的 `@edit` 命令不再把自己写进已保存的命令里——它不进 `config.json`、不出现在设置的命令列表中，但在命令列表里仍可用；旧版本存下的副本会被清理，你自己写的命令不受影响。
- Linux：设置窗口已打开时运行 `@stats` 或 `@settings`，现在会把窗口抬到前面并切到对应页面，不再毫无反应。
- Linux：设置里 Ctrl+Alt+W 不再删词、Ctrl+Alt+Q 不再退出——只有单独的 Ctrl+W 和 Ctrl+Q 才起作用。
- Linux：字段语言是法语、韩语或其他语言时，“按 Shift”提示会写明那个语言，不再一律说是英文。
- Linux：首次运行检查时钥匙串没有回应，不再立刻重复询问，解锁提示不会反复弹出。
- Linux：`café`、`well-known` 这类词补全后会补上空格；`@edit` 的说明在两种界面语言下都正确；命令编辑器里 Ctrl+W 也能删前一个词。
- Linux：不合法的自定义命令名在编辑器打开时就会被标出；个人词典的文案与即时重新部署的行为对齐。
