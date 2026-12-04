---
name: nodeseek-build-performance
description: 优化 NodeSeek 本地构建与测试，处理新 worktree 冷构建、Xcode 编译缓存未命中，以及编译、E2E 和多台模拟器叠加造成的 Mac 内存压力与 CPU 满载。
---

# NodeSeek 本地构建加速

## 选择验证路径

- 纯 `SharedCore` 改动用 `make spm-test`。依赖 App 的测试用 `make xcode-test-class TEST="类名 …"`，将相关类合在一次调用中，共用一次构建。
- 同一 worktree 复用 DerivedData 做增量构建。每个并行 worktree 使用自己的 DerivedData，默认的 `.build/XcodeDerivedData` 是相对当前工作树的路径。同一个 DerivedData 同时只交给一个 Xcode 构建写入。
- 从 `xcrun simctl list devices booted` 选择合适的普通 iPhone。需要换设备时用 `xcrun simctl list devices available` 查 UDID，并传入 `SIMULATOR_ID`，让构建和测试使用同一个目标。

## 控制 Mac 内存压力

并发与暂停条件见 [AGENTS.md 的本地构建、模拟器与内存](../../../AGENTS.md#本地构建模拟器与内存)。执行时按以下步骤检查：

1. 用 `xcrun simctl list devices booted` 记录已有设备，用 `pgrep -fl 'xcodebuild|swift-build|swift-test'` 查看已有构建或测试，再用 `sysctl kern.memorystatus_vm_pressure_level vm.swapusage` 查看整机内存压力。本机压力值 1 为正常、2 为警告、4 为危急。交换空间在压力恢复后仍可能保持占用，以当前压力等级决定是否继续。
2. 单测、E2E 和手工验证复用选定的 UDID。切换机型时，等当前测试退出，对本轮专用且已用完的设备执行 `xcrun simctl shutdown "$simulator_id"`，再启动下一台。真机安装可复用与当前代码一致的签名产物。
3. 出现内存警告时，用 `ps -axo rss,pid,comm | sort -nr | head -15` 定位占用较大的进程（RSS 单位为 KiB）。结束本任务多余的进程后，重新检查压力。恢复构建时可设 `XCODE_JOBS=1`，该参数只限制单次 Xcode 构建的并发数。

## 跨 worktree 复用编译结果

Xcode 27 及以上在新 worktree 或新的 DerivedData 中优先使用 `XCODE_CACHE=1`。Makefile 会将 Swift 和 Clang 的源码路径映射为一致的前缀，共享 CAS 编译缓存，同时关闭本次命令行构建索引。参数和默认路径见[常用验证命令](../../../docs/project-overview.md#3-常用验证命令)。

```bash
make xcode-test-class TEST=CommentPinTests SIMULATOR_ID="$simulator_id" XCODE_CACHE=1
```

将 `simulator_id` 设为选中的设备 UDID。排查缓存时加 `XCODE_CACHE_REMARKS=YES`，检查日志中的 Swift `Replay cache hit` 和 Clang `replayed cache hit`。比较耗时时固定提交、Xcode、SDK、模拟器目标、依赖和并发数，分别使用新的 DerivedData，并记录完整构建时间与命中情况。

2026 年 12 月 4 日，本机 Xcode 27.2 对同一提交、同一已解析依赖目录和两个独立 worktree 串行构建。首次填充缓存耗时 202 秒，第二个 worktree 耗时 68 秒，随后 6 项 `CommentPinTests` 通过。这是可复用输入的实测基线。

## 降低 CPU 峰值

- 本地 Xcode 默认 `XCODE_JOBS=2`，这是每次构建的并发上限。机器已忙时，等现有重任务完成再启动构建，或用 `XCODE_JOBS=1` 降低下一轮负载。
- 错开 SwiftPM 冷编译、Xcode 构建和模拟器启动。Duo 验证排在编译结束后。
- 用 `top -l 1 -n 0` 查看整机 `CPU usage` 的空闲率，用 `ps -axo pid,ppid,%cpu,etime,comm | sort -k3,3nr | head -12` 定位占用来源。单个编译进程接近 100% 通常是占满一个核心。整机空闲率持续接近 0% 时，先暂缓启动新的重任务，并区分编译、测试和模拟器后台进程。
