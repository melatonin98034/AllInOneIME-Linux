---
section: Fixed
---

## en

- Settings window: "Open Settings" from the first-run window (and clicking the launcher again) now brings the already-open settings window to the front, on the AI page where the first-run window asked for it, instead of doing nothing.
- Saving on one settings page no longer throws away unsaved edits on the other pages: only the saved page is refreshed. "Save agent settings" also no longer overwrites the "Words to hide" list from the More page.
- The type-out rate field now offers the same range the tool accepts (1/6–40 characters a second), and the More page checks every field before saving, so a save can't half-apply. "Start input" now lists only the checked input languages, so the choice can't be silently reverted.
- A provider's base URL and the custom agent command are sent to `allinoneime-config` on standard input (`base-url-for <provider> -`, `agent-command -`) instead of on its command line, where other local users could read them in `/proc`; the argument forms still work in a terminal.
- In the Chinese interface the settings tab names are now translated too, and input-language names follow the interface language (Chinese or English) instead of always showing in Chinese. The first-run window likewise follows the saved interface language, not only the locale.
- Settings no longer crashes at startup if the first-run program isn't executable; it says so instead. A custom command's saved timeout outside the editor's 1–120 second field is kept as saved unless the field is changed, and "Test connection" now waits as long as the tool itself does (up to five minutes) instead of giving up after two.

## zh-CN

- 设置窗口：从首次运行窗口点“打开设置”（或再次点击启动器）现在会把已打开的设置窗口带到前面，并切到首次运行窗口所指的 AI 页，不再毫无反应。
- 在一个设置页保存不再丢弃其他页未保存的编辑：只刷新保存的那一页。“保存 Agent 设置”也不再顺带覆盖“更多”页的“要隐藏的词”列表。
- 逐字打出速率现在与工具接受的范围一致（每秒 1/6–40 字），“更多”页在保存前会先校验全部字段，保存不会只生效一半。“起始输入”现在只列已勾选的输入语言，所选不会再被悄悄还原。
- 服务商的服务地址与自定义 Agent 命令现在通过标准输入传给 `allinoneime-config`（`base-url-for <provider> -`、`agent-command -`），不再出现在命令行上被本机其他用户从 `/proc` 读到；终端里原来的参数形式仍可用。
- 中文界面下设置窗口的页签名称现在也会翻译，输入语言名称随界面语言显示（中文或英文），不再总是中文。首次运行窗口同样看保存的界面语言，不只看 locale。
- 首次运行程序不可执行时设置窗口不再在启动时崩溃，而是给出提示。自定义命令已保存的超时若超出编辑器 1–120 秒的字段范围，未改动该字段时会原样保留；“测试连接”现在与工具本身等待一样久（最长五分钟），不再两分钟就放弃。
