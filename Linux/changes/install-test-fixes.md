---
section: Fixed
---

## en

- Linux: a fresh install no longer fails `@improve` in silence — the hosted provider this platform can't offer is mapped to the Claude API, the panel shows why a request failed ("No API key for the Claude API: add one in the settings"), and Settings marks hosted/Apple unavailable with what to pick instead.
- Linux: a damaged `config.json` is no longer silent — the field says the config couldn't be read (with its path) and defaults are in use, and Settings opens with an error banner instead of blank fields.
- Linux: holding the voice key with voice on but no voice package installed now reports "Dictation unavailable: the voice package (allinoneime-voice) isn't installed" instead of doing nothing.
- Linux: first typing for a user with no default keyring no longer pops up the keyring-creation dialog and steals the keystrokes; secret reads and the background salt write never prompt.
- Linux: Simplified/Traditional and scheme changes reach the field being typed in (the first keys while the dictionaries redeploy show the loading notice), instead of only the next field focused.
- Linux: Wubi 86 and Zhuyin, whose data isn't in the package, are marked unavailable in Settings and the field says full pinyin is used for now, instead of silently falling back.
- Linux: while the dictionaries deploy on a cold start, full-pinyin letters are held with the "Loading the dictionaries" notice instead of landing in the field as English.
- Linux: `@note`'s default destination is shown as the local Notes folder (Markdown) it actually saves to, not "Apple Notes — unavailable on this platform".
- Linux: Settings switches are normal switch width again, not stretched across the whole row.
- Linux: the clipboard-history hint says "Kept on this device only; turn it off in Settings → General", not the Mac's wording.

## zh-CN

- Linux：全新安装不再让 `@improve` 静默失败——本平台没有的 hosted 服务会映射到 Claude API，面板会说明失败原因（“No API key for the Claude API: add one in the settings”），设置里也会把 hosted/Apple 标为此平台不可用并说明该选什么。
- Linux：`config.json` 损坏不再静默——输入字段会提示配置文件读不了（带路径）、暂时用默认设置，设置窗口打开时显示错误横幅而不是空白字段。
- Linux：开了语音但没装语音包时按住语音键，现在会提示“语音输入不可用：没有安装语音包（allinoneime-voice）”，不再毫无反应。
- Linux：没有默认钥匙串的用户首次打字，不再弹出创建钥匙串的对话框抢走按键；secret 读取和后台 salt 写入都不弹窗。
- Linux：简繁与输入方式的切换会到达正在打字的字段（词库重新部署期间的头几个键显示加载提示），不再只对下一个聚焦的字段生效。
- Linux：数据不在包里的五笔 86 和注音，在设置里标为此平台不可用，字段里也会说明暂时用全拼，不再静默回退。
- Linux：冷启动词库部署期间，全拼字母会被“词库准备中”提示挡住，不再以英文落进字段。
- Linux：`@note` 的默认目的地显示为它实际保存的本地 Notes 文件夹（Markdown），不再是“Apple Notes — unavailable on this platform”。
- Linux：设置里的开关恢复正常宽度，不再被拉满整行。
- Linux：剪贴板历史提示改为“只存在这台设备上；在设置 →「通用」→「剪贴板历史」里可以关掉”，不再是 Mac 的文案。
