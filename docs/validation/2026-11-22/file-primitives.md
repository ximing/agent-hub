# T03 文件原语 POC 证据

日期：2026-11-22。只记录本机实测。未改台账、用户 home、真实 Agent 配置或 Inwit。试验目录是 `FileManager.temporaryDirectory` 下的 `filebackend-<uuid>/`，进程结束时删除。没有调用 `FileManager.replaceItem`。

## 平台

| 项 | 实测 |
|---|---|
| 系统 | macOS 15.6 (Build 24G84) |
| 架构 | arm64 |
| 文件系统 | APFS。`fstatfs` 的 `f_fstypename` 为 `apfs`，本次临时目录 `fsid=16777229,26` |
| Swift | Apple Swift 6.2.1 (swiftlang-6.2.1.4.8) |
| 包 | `swift/FileBackend`，最低 macOS 14 |
| 命令 | `cd swift/FileBackend && swift test` |
| 结果 | XCTest `FilePrimitiveTests` 16 项，0 失败，11.450 秒。Swift Testing 套件 0 项，与本次无关 |

结论只覆盖这一组。其他系统、架构、文件系统是 NOT_RUN。

## Flag 与头文件

数值同时来自 SDK 头文件和进程内链接常量。`testRuntimeFlagsAndAPFSProbe` 断言运行时值与下表一致，并打印 `FILEBACKEND_EVIDENCE`。

| 符号 | 值 | 来源 |
|---|---|---|
| `O_NOFOLLOW` | `0x100` (256) | `MacOSX.sdk/usr/include/sys/fcntl.h` |
| `O_CREAT` | `0x200` (512) | 同上 |
| `O_EXCL` | `0x800` (2048) | 同上 |
| `O_DIRECTORY` | `0x100000` (1048576) | 同上 |
| `O_CLOEXEC` | `0x1000000` (16777216) | 同上 |
| `O_NOFOLLOW_ANY` | `0x20000000` (536870912) | 同上。`/tmp`、`/var` 是符号链接，整条路径带此 flag 会 `ELOOP`，所以只记录、不用于首次打开 |
| `F_GETPATH` | 50 | 同上 |
| `F_FULLFSYNC` | 51 | 同上 |
| `AT_SYMLINK_NOFOLLOW` | `0x20` (32) | 同上 |
| `RENAME_SWAP` | `0x2` | `usr/include/sys/stdio.h` |
| `RENAME_EXCL` | `0x4` | 同上 |
| `RENAME_NOFOLLOW_ANY` | `0x10` | 同上 |
| `VOL_CAP_INT_RENAME_SWAP` | `0x00040000` | `usr/include/sys/attr.h` |
| `VOL_CAP_INT_RENAME_EXCL` | `0x00080000` | 同上 |

`getattrlist(ATTR_VOL_CAPABILITIES)` 在该 APFS 卷上报告 `RENAME_SWAP` 与 `RENAME_EXCL` 均为有效且支持。目录符号链接加 `O_NOFOLLOW|O_DIRECTORY` 返回 `ENOTDIR` (20)；文件符号链接加 `O_NOFOLLOW` 返回 `ELOOP` (62)。排他失败是 `EEXIST` (17)。判断符号链接以 `fstatat(..., AT_SYMLINK_NOFOLLOW)` 的类型为准，不只看 errno。

Swift 不能直接调用可变参数的 `fcntl(F_GETPATH)`（按普通三参数调用会 `EFAULT`）。`Sources/FileBackendC/getpath.c` 的 `filebackend_getpath` 在 C 里调用它。数据与 journal 用 `F_FULLFSYNC`，失败才退回 `fsync`。

## 选用的原语

打开授权根时，`open` 允许用户给出的路径含已有中间符号链接（否则过不了 `/var` → `/private/var`）。然后 `F_GETPATH` 取 vnode 路径，从 `/` 起逐组件 `openat(O_DIRECTORY|O_NOFOLLOW)`，记录每一级 `st_dev` + `st_ino`，以及 `fstatfs` 的 `f_fsid`。之后创建、替换、删除只从该 dirfd 做 `openat` / `renameat` / `linkat` / `renameatx_np`，不再把绝对路径交给 `open`。

重新校验用打开时记下的组件链，不用后来的 `F_GETPATH`。父目录被 rename 走之后，`F_GETPATH` 会跟着新路径走，会把“父目录已经换成指向别处的符号链接”误判成仍可写。

| 动作 | 原语 | 原因 |
|---|---|---|
| 新建 | `openat(O_CREAT\|O_EXCL\|O_NOFOLLOW)` | 已存在则 `EEXIST`，不截断对方内容 |
| 保全旧对象 | `renameat` 到 `.filebackend/recovery/<id>/preserved` | 挪走的是当时目录项上的 inode，不是更早的拷贝 |
| 文件发布 | `linkat` 另一个 inode | 目标已存在则 `EEXIST`，不覆盖。保留的新字节在 `new-bytes`，与发布 inode 不是同一个，避免就地覆写把新产物一起改掉 |
| 目录发布 | `renameatx_np(..., RENAME_EXCL)` | 非特权进程不能硬链接目录。目标已存在则 `EEXIST`，不覆盖 |
| 冲突 | 停在 `EXTERNAL_WRITE_CONFLICT` | 不把保全对象换回原名，避免盖住第三次写入 |
| 持久化 | journal 原子 rename + 目录 `F_FULLFSYNC` | 崩溃后看到的是上一份完整 JSON |

`RENAME_SWAP` 本卷可用，但没有用作发布原语。交换会在核对被换走的字节之前就把新内容放到目标名上，而且 journal 无法和这次 syscall 成一个原子操作。现在的顺序是：先把当时的目录项挪进恢复区并 fsync journal 到 `preserved`，再核对 inode 与 SHA-256，相符才排他发布。

跨卷 `EXDEV` 不做复制后再 unlink。那种退路会丢掉“保全的是实际 inode”这个性质。

Journal 阶段：

| 阶段 | 含义 |
|---|---|
| `prepared` | 未开始改用户可见名字。目录切换若只写了一部分暂存文件，停在这里 |
| `staged` | 新字节已在受管区，用户可见名字还没动 |
| `preserved` | 已保全。用户名上当时的 inode 在恢复区 |
| `replaced` | 新对象已经挂到用户名上，尚未验收为提交 |
| `committed` | 验收通过。删除没有 `replaced`：名字已经因 `renameat` 离开，唯一副本留在恢复区 |
| `conflict` / `aborted` | 终态。不自动换回 |

`enableAutomaticReplace` 仅当打开时的探针全部通过才为 true：`O_EXCL` 不覆盖、`renameat` 保住同一 inode、`linkat` 不覆盖、目录 `RENAME_EXCL` 不覆盖、目录符号链接不跟随、journal 往返、以及“哈希通过后被改写则两边都在且不装回”。本机探针全部 pass，因此自动替换启用。`forceDisableAutomaticReplace: true` 不能把失败探针抬成启用；它只强制关闭。关闭时 `stageReplace` / `commitReplace` 抛 `disabled`，不写目标，也不退回覆盖。

## 场景

字节都是从锚定根用 `openat` 再读出来比对的，不是只看错误码。

| 场景 | 测试 | 结果 |
|---|---|---|
| D-12 哈希检查之后、替换之前目标被改 | `testExternalModifyAfterHashCheckKeepsBothVersions` | PASS。保全对象是改写后的 `VERSION-B-ONLY`（同一 inode）。新产物 `VERSION-N-ONLY` 在 `new-bytes`。原名不存在。阶段是 `conflict`，不是把期望中的旧内容换回去 |
| D-13 父目录换成指向树外的符号链接 | `testParentSymlinkDoesNotWriteOutsideOrIntoOldRoot` | PASS。错误码 `ROOT_IDENTITY_CHANGED`。探针字节不在外部 `outside/root`，也不在原来的 `parent.real/root` |
| D-13 同名并发创建 | `testExclusiveCreateDoesNotOverwrite`（40 轮双线程）、`testExclusiveCreateTwoProcesses`（6 轮两个 `filebackend-crash create` 进程，打开完成后再一起放行） | PASS。文件内容恰是赢家的整段字节。输家是 `ALREADY_EXISTS` |
| D-14 删除过程中目标被修改 | `testDeleteCapturesModifiedBytesAndDoesNotUnlinkThem` | PASS。保全 inode 与修改前相同，字节是修改后的 `DELETE-B-ACTUAL`，`nlink >= 1`，读两次仍在。原名不存在。阶段 `conflict`。同一测试还在 `preserved` 之后把第三版放到原名上再恢复：第三版不变，被保全的原文仍在，不标 `committed` |
| D-14 旧 fd 在替换后继续写 | `testOldHandleWritesPreservedInodeAfterCommit` | PASS，范围见下节。`pwrite` 返回写入长度（挡不住）。多出来的字节在恢复区的旧 inode 上，目标名仍是 `v2` 且 inode 不同。journal 仍是 `committed` |
| D-15 替换后崩溃，不盖第三版 | `testInProcessRecoveryDoesNotClobberThirdVersion`（停在 `replaced` 后就地写成第三版）、`testRecoveryFromPreservedDoesNotInstallOverThirdFile`（停在 `preserved` 后原名出现第三版）、`testSigkillRecoveryDoesNotClobberThirdVersion`（子进程停在 `preserved` 并 fsync ready 文件后被 `SIGKILL`，新进程恢复） | PASS。第三版字节保持不动。旧 inode 与新字节副本都还在。阶段不是 `committed`。`terminationReason == .uncaughtSignal` |
| D-15 干净中断可以做完 | `testRecoveryCompletesCleanPreservedReplaceWithoutThirdWrite`、`testDirectoryRecoveryPublishesOnlyCompleteTree` | PASS。没有第三方占用时，恢复把完整新内容发布出去，旧树/旧文件仍在恢复区 |
| D-15 多文件目录中断 | `testDirectorySwitchInterruptDoesNotCommitPartialTree` | PASS。只写完 1/2 个暂存文件时阶段是 `prepared`，提交调用变成 `aborted`，活目录两个文件都还是原字节。保全之后删掉暂存树的一个文件并在原名放上第三方目录：恢复后第三方 `c.txt` 仍在，旧目录两个文件都在恢复区，没有 `pkg/a.txt`，阶段不是 `committed` |
| D-15 冲突材料不被 GC | `testReapKeepsConflictMaterialAndDropsOnlyCommittedPreimage` | PASS。`reap(ttl: 0)` 留下冲突双方，只删除已提交尝试的 preimage。已提交目标文件还在 |
| 成功替换对照 | `testSuccessfulReplacePreservesOldInode` | PASS。新字节在原名，旧字节在恢复区，inode 与替换前相同 |
| 禁用开关 | `testDisabledReplaceDoesNotModifyTarget` | PASS。探针本会启用，强制关闭后 `enableAutomaticReplace == false`，替换抛 `disabled`，目标 inode 与字节不变 |
| 能力探针 | `testRuntimeFlagsAndAPFSProbe` | PASS。见上面的 `FILEBACKEND_EVIDENCE` 行 |

没有 FAIL、BLOCKED。下面这些是 NOT_RUN，不能当成通过。

## 未保证的边界

- 不是绝对无竞态。重新校验和随后的 `renameat`/`linkat` 不是同一个 syscall。父路径在校验之后、syscall 之前被换成符号链接时，已经拿着的 dirfd 仍指向原 inode，写入不会跟着新链接进另一个根，但可能仍写进原 inode。调用开始前已经换链的情况会停住，这是上面的测试覆盖的。
- 不监控提交之后的旧 fd。那些写入会落在恢复区里的旧 inode 上，直到有人删掉恢复区。不会合并进新文件，也不会把已提交的 journal 改回冲突。持有旧 inode 的进程可以一直写。
- 检测到活动写入或内容和预期不符就停，保留双方。不做三方合并。
- 目录不能硬链接。`RENAME_EXCL` 之后新目录 inode 只挂在目标名上。若之后有人把这个目录改名搬走，恢复区没有第二份新目录 inode。旧目录 inode 仍在恢复区。恢复看到目标名上是另一个 inode 时不覆盖。
- 文件的保留新字节是另一份 inode，不是“发布 inode 的硬链接”。就地覆写目标不会毁掉 `new-bytes`。这不表示发布 inode 上的后续写入会被自动合并。
- 删除在校验完成前不 `unlink` 恢复区里的唯一副本。校验失败也不 unlink、不换回。已提交且超过 TTL 的 preimage 才会被 `reap` 删掉；冲突和未完成阶段不会。
- 不复制 ACL / xattr。发布 inode 使用预期文件的 POSIX 权限位（`mode & 0o777`）。这项没有单独的 xattr 测试。
- 不处理跨卷替换，不提供 `EXDEV` 下的复制删除退路。
- Hub 进程锁、baseline、清单和网络计划不在这个包里。
- 初始 `open` 会跟随用户路径里已经存在的中间符号链接一次，用来得到真实 vnode。授权根最后一级若本身是符号链接则拒绝。
- 未在 APFS 以外、macOS 15.6 arm64 以外验证。探针失败时 `enableAutomaticReplace` 保持 false，替换 API 返回 `disabled`，不会静默改用覆盖写。
