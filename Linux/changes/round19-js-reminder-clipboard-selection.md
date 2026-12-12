---
section: Fixed
---

## en

- Linux: `@js` evaluates again — `6*7+1` answers 43 and `Math.max(6,7)` answers 7, run in the engine's own `--run-js` child (QuickJS), as on the Mac, instead of staying literal with no error.
- Linux: a timed Chinese reminder lands on the day it names — 「明天三点提醒我喝水」 is stored for tomorrow at 15:00 (Linux had no date detector, so 明天 was left in the title and the time read as today's), and its alarm fires from the watcher where no systemd user manager runs.
- Linux: clipboard history records and pastes again — its tools start from the user's home folder (a session launched from a folder the user can't enter made every spawn fail, so Ctrl+V claimed the clipboard was empty), and each poll closes its pipes instead of leaking a descriptor until the engine hit its open-file limit.
- Linux: `@improve` on a selection sends in ordinary GTK fields (Mousepad) — a field that tells its surrounding text but never set a content type is no longer read as a possible password field, so the selection the panel prefilled is the text Return sends; a password/PIN purpose or the private hint still reads as nothing.

## zh-CN

- Linux：`@js` 能求值了——`6*7+1` 答 43、`Math.max(6,7)` 答 7，在引擎自己的 `--run-js` 子进程（QuickJS）里跑，和 Mac 一样，不再原样留着也不报错。
- Linux：带时间的中文提醒落在它说的那天——「明天三点提醒我喝水」存为明天 15:00（Linux 没有日期检测器，明天曾留在标题里、时间被读成今天），没有 systemd 用户管理器时由 watcher 触发。
- Linux：剪贴板历史能记录、能粘贴了——它的工具从用户主目录启动（会话从用户进不去的文件夹启动时每次 spawn 都失败，Ctrl+V 因此说剪贴板是空的），每次轮询也关掉自己的管道，不再漏文件描述符直到引擎撞上打开文件上限。
- Linux：在普通 GTK 字段（Mousepad）里选区 `@improve` 能发出去了——告诉了 surrounding text 却从没设 content type 的字段不再被当作可能的密码字段，面板预填的选区就是回车发出的文字；密码/PIN purpose 或 private hint 仍然什么都不读。
