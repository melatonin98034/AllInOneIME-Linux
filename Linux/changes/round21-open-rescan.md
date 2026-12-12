---
section: Fixed
---

## en

- Linux: `@open`'s file index no longer follows a folder that was swapped for a symbolic link pointing outside the indexed folders (for example `Documents` replaced by a link to `~/.config`), so file names from outside the indexed folders never leak into search results.
- Linux: when a large batch of files lands in an indexed folder at once, `@open`'s incremental rescan now stops at the same index size limit as the first scan, so search stays responsive instead of the index growing without bound.

## zh-CN

- Linux：`@open` 的文件索引不再跟随被换成指向索引范围外符号链接的文件夹（例如 `Documents` 被换成指向 `~/.config` 的链接），索引范围外的文件名不会再漏进搜索结果。
- Linux：大量文件一次性涌入被索引的文件夹时，`@open` 的增量重扫现在与首次扫描一样在索引上限处停下，搜索保持流畅，索引不再无上限增长。
