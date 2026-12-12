---
section: Added
---

## en

- AllInOneIME now has a Linux version (IBus): the same Core as macOS, with Rime pinyin, shuangpin, Zhuyin, Wubi 86 and Quick input, the Magic Key and @ commands, AI providers and CLI sessions (Claude Code, Codex, Antigravity, Kiro), a settings window, clipboard history, @open search, notes and reminders, on-device voice input, and a .deb package (with the voice assets as a separate optional package).

- Quick （速成） now engages in the packaged Linux build, cold start and runtime switch alike; the settings window gained the typing controls (scheme, characters, candidate layout, output languages, fuzzy pinyin, removed candidates, English words, AWS profile, Rime folder) and Notion target resolving, candidate layout reaches the candidate window, and reminder/agent notifications show their own text over D-Bus.
- Voice input: letting go of the voice key the instant it is pressed (or while the recorder is still starting) now ends the dictation cleanly instead of leaving the panel listening or the recorder running.
- Hardening from the two-reviewer recheck: API keys rewritten in the same second can no longer be lost, a corrupt history/settings file that cannot be moved aside is never overwritten, concealed clipboard copies are rechecked after the read (and not recorded at all where the desktop cannot list the offer), the settings window's single-instance lock and the first-run flag refuse symlinks, saving settings reports exactly which steps took effect when one fails, and the first-run window now speaks Chinese on a Chinese locale.
- The settings window's Chinese now covers its whole structural text — frame titles, explanatory text, empty states, placeholders and the static drop-down rows included (the Linux interface is Chinese/English only, by the owner's decision; runtime messages and the `allinoneime-config` CLI stay English).

## zh-CN

- AllInOneIME 新增 Linux 版本（IBus）：与 macOS 共用同一套 Core，支持 Rime 拼音、双拼、注音、五笔 86 与速成输入、Magic Key 与 @ 命令、AI 服务与 CLI 会话（Claude Code、Codex、Antigravity、Kiro）、设置窗口、剪贴板历史、@open 搜索、笔记与提醒、本机语音输入，并提供 .deb 安装包（语音资产为单独的可选包）。
- 速成在 Linux 打包版里现在能正常启用（冷启动与运行时切换均可）；设置窗口补齐输入控件（输入方式、简繁、候选布局、输出语言、模糊拼音、已删除候选、英文词、AWS profile、Rime 文件夹）与 Notion 目标解析，候选布局真正作用到候选窗，提醒/Agent 通知经 D-Bus 显示原文。
- 语音输入：按下语音键立刻松开（或录音还在启动时松开）现在会干净地结束听写，不再让面板一直停在聆听状态、也不再让录音继续跑。
- 双人审查复核加固：同一秒重写的 API 密钥不再丢失；损坏且无法移开的历史/设置文件永不被覆盖；concealed 剪贴板复制在读取后复查（桌面无法列出 offer 时不记录）；设置窗口单实例锁与首次运行标记拒绝 symlink；保存设置失败时明确报告哪几步已生效；首次运行窗口在中文 locale 下显示中文。
- 设置窗口的中文现在覆盖全部结构文本——包括分组标题、说明文字、空状态、占位文字与下拉框的静态选项（Linux 界面只做中英，为 owner 的决定；运行时消息与 `allinoneime-config` CLI 保持英文）。
