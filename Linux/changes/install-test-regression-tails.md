---
section: Fixed
---

## en

- Linux: with the keyring locked after a restart, an AI request now says the keyring is locked and asks for it to be unlocked, instead of wrongly saying no API key is saved.
- Linux: letters held while the dictionaries deploy are no longer held forever if deployment stalls — after a timeout they go in as typed and later letters pass through — and typing in a field that is actually in English is never held just because the default input is Chinese.
- Linux: the dictation-unavailable notice now appears only after the voice key is held, not on a tap or a Ctrl shortcut, and it dismisses itself after a few seconds.
- Linux: Settings now follows the engine's own answer for Wubi 86 and Zhuyin availability, so either can be picked once its data is installed instead of staying blocked.
- Linux: saving the Notes page no longer discards a folder edited on that page; choosing Notion as the destination is kept while the folder path is stored.
- Linux: fixed a small libsecret memory leak when checking the default keyring collection.

## zh-CN

- Linux：重启后钥匙串锁定时，AI 请求现在会如实提示钥匙串被锁定、请先解锁，不再误报没有保存 API key。
- Linux：词库部署期间被暂存的字母不再可能被无限期吞掉——部署卡住超时后会按原样输入，之后打的字母直接进字段；实际在打英文的字段也不会只因默认输入是中文就被暂存。
- Linux：语音不可用提示现在只在按住语音键后出现，轻点右 Ctrl 或用 Ctrl 快捷键不会触发，提示也会在几秒后自动消失。
- Linux：设置页现在以引擎对五笔 86、注音数据是否到位的判断为准，数据装好后即可选择，不再一直挡着。
- Linux：在 Notes 设置页保存时不再丢弃同页改过的文件夹；目的地选 Notion 时会保留 Notion，同时存下文件夹路径。
- Linux：修复检查默认钥匙串集合时一个小的 libsecret 内存泄漏。
