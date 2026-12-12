---
section: Fixed
---

## en

- Linux: a new install types Chinese at once — Chinese and English are both on and fields start in Chinese, so `nihao` offers 你好 without first finding the input-language checkboxes in Settings → General (uncheck Chinese there, or set Start input to English, to type English only; a saved config is never changed).
- Linux: Zhuyin and Wubi 86 type from the package — their data (rime-bopomofo, rime-terra-pinyin, rime-stroke and rime-wubi, the same files the Mac app carries) is in the `.deb` now, instead of the settings offering two schemes that could not type.
- Linux: `@settings` (and the stats command, which opens Settings → This Week) opens the settings window again — it starts from the user's home folder now, not from whatever folder the IBus daemon happened to be launched in, which could make the start refuse with "Permission denied" while launching Settings by hand worked.

## zh-CN

- Linux：新安装直接能打中文——中文和英文默认都开、起始输入为中文，打 `nihao` 就有“你好”，不用先去设置 →「通用」里找输入语言勾选框（只打英文的话在那里取消勾选中文，或把起始输入设为英文；已保存的配置不会被改动）。
- Linux：注音和五笔 86 在包里就能打了——它们的数据（rime-bopomofo、rime-terra-pinyin、rime-stroke、rime-wubi，与 Mac 版带的是同一批文件）现在进了 `.deb`，不再是设置里能选却打不出的两种输入方式。
- Linux：`@settings`（以及打开设置 →「本周」的 stats 命令）能打开设置窗口了——它现在从用户主目录启动，不再从 IBus 守护进程碰巧被启动的那个文件夹启动；后者会让启动被“Permission denied”拒绝，而手动打开设置却正常。
