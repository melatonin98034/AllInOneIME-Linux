---
section: Fixed
---

## en

- Linux packaging: the voice package's `whisper-cli` is now built portable (no AVX-512, so it no longer crashes on CPUs without it) and the voice build refuses a non-portable binary; the main package declares `libxml2`, names Ubuntu 24.04+/Debian trixie as its target, and carries the third-party license notices for the code compiled into it. The repository root now carries the same FSL-1.1-ALv2 `LICENSE` as the core.

## zh-CN

- Linux 打包：语音包的 `whisper-cli` 改为可移植构建（无 AVX-512，不再在没有该指令集的 CPU 上崩溃），语音打包会拒绝不可移植的二进制；主包补上 `libxml2` 依赖、写明目标为 Ubuntu 24.04+/Debian trixie，并带上编入二进制的第三方 license 声明。仓库根目录补上与 Core 相同的 FSL-1.1-ALv2 `LICENSE`。
