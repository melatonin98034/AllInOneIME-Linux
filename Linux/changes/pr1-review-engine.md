---
section: Fixed
---

## en

- Linux: clicking a candidate after the panel has paged (clipboard history past ten rows, a long conversation) now picks the row clicked, and the panel's page and cursor buttons move the highlighted row instead of doing nothing.
- Linux: a reset in the same field (a click, a caret move) no longer loses the selection or the password-field state, and answers already queued for the session are no longer dropped with it.
- Linux: pinyin is ready as soon as the engine starts when nothing needs deploying, instead of about ten seconds of Latin typing after every start; librime is finalized cleanly when the engine process ends.
- Linux: autocomplete's ghost suggestion is cleared, never committed into the field, when the field loses focus.
- Linux: letting go of the voice key stops the recording at once, even while a partial recognition pass is still running.
- Linux: per-app settings no longer follow a stale X11 window while a native Wayland app is focused (XWayland apps keep their identity), a second engine process exits instead of sitting unreachable, and Super chords from XIM clients are recognised.

## zh-CN

- Linux：面板翻页后（剪贴板历史超过十行、长对话）点击候选现在选中的就是点中的那一行；面板的翻页与光标按钮也会移动高亮行，不再点了没反应。
- Linux：同一字段里的 reset（点击、移动光标）不再丢掉选区和密码字段状态，已经排队等着交给会话的答案也不会再被一起丢掉。
- Linux：无需部署时引擎一启动拼音就能用，不再每次启动后约十秒只能打拉丁字母；引擎进程结束时 librime 会干净地 finalize。
- Linux：字段失去焦点时，自动补全的 ghost 建议会被清除，绝不会被提交进字段。
- Linux：松开语音键立刻停止录音，即使部分识别还在跑。
- Linux：原生 Wayland 应用聚焦时，每应用设置不再跟随过期的 X11 窗口（XWayland 应用保留其身份）；第二个引擎进程会退出而不是不可达地挂着；XIM 客户端的 Super 组合键也能被识别。
