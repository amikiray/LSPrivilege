# Sony Xperia 1 IV (A201SO) 5.10.198 临时 root 重试脚本

[retry-root.ps1](retry-root.ps1) 是 A201SO 设备 gate 使用的自动重试脚本的整理版。
它等待手机启动、关闭无线电、安装 `.dev` APK、启动 Shizuku、驱动 LSPrivilege
界面执行 exploit，并在 native 完成 W2/handoff 后停止；如果 exploit landing miss
导致 kernel panic 重启，则自动开始下一次尝试。

> **重要：这是临时 root。** 当前 root 只对本次 boot 有效，重启或断电后失效。
> 脚本不会解锁 Bootloader、不会清数据、不会刷写分区；它只会安装/更新 `.dev`
> App、启动 Shizuku、切换飞行模式/WiFi/蓝牙，并在需要时重启设备。
>
> 只适用于 Sony Xperia 1 IV `A201SO`（nagara / PDX-223，SM8450），内核
> `5.10.198-android12-9-00027-g518b72930b2b-ab11576607`。不要在其它机型上运行。

## 先决条件

- Windows 10/11 + PowerShell 7 + Android platform-tools（`adb`）。
- 手机已开启 USB 调试并授权当前电脑；执行期间保持 USB 连接。
- 手机上已安装：
  - Shizuku（`moe.shizuku.privileged.api`）；
  - KernelSU 管理器（`me.weishu.kernelsu`）；
  - 官方 LSPrivilege 可以保留，不要卸载；脚本使用独立的 `.dev` 包。
- 已构建含当前分支 native 和 A201SO profile 的 `.dev` debug APK。构建时使用：

  ```powershell
  .\gradlew.bat :app:assembleDebug -PdevPackageSuffix=true --console=plain
  ```

  如果本机 Gradle 的 native 任务失败，先按仓库说明用 NDK 构建 `src` 下的
  native，之后再用 `-x buildLSPrivilegeNative` 构建 APK；脚本只安装现成 APK，
  不会自动构建。APK 默认在 `build\app\outputs\apk\debug\`（或
  `app\build\outputs\apk\debug\`）。
- 建议临时取消锁屏密码并保持屏幕可唤醒；脚本会发送唤醒/解除 keyguard 的
  输入，但无法处理安全锁屏密码。
- 当前脚本按中文 UI 标签工作：LSPrivilege 的 `执行`、`Shizuku 已就绪`、
  `始终允许`，以及 KernelSU 管理器的 `以 Root 权限运行 adbd 守护进程`。
  App/管理器语言或布局变化时需要调整标签或坐标。

## 运行

在仓库根目录执行（`<serial>` 换成 `adb devices` 看到的设备序列号；如果只连接
一台已授权设备，可省略 `-Serial` 自动识别）：

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\tools\sony-a201so\retry-root.ps1 `
  -Serial <serial> `
  -MaxAttempts 8
```

常用参数：

| 参数 | 说明 |
| --- | --- |
| `-Serial` | ADB 序列号；省略时要求恰好一台已授权设备在线 |
| `-Adb` | `adb.exe` 路径；默认用 PATH 或 Android SDK |
| `-Apk` | `.dev` debug APK 路径；省略时自动选构建目录中最新的 APK |
| `-MaxAttempts` | 最多尝试次数，默认 8 |
| `-LogPath` | 脚本日志，默认 `%TEMP%\lsprivilege-retry-loop.log` |

脚本会依次：

1. 等待 `sys.boot_completed=1`，确认机型是 `A201SO`，等待 40 秒稳定；
2. 打开飞行模式并关闭 WiFi/蓝牙；
3. 确认 Shizuku 的安装路径，解析 `lib/arm64/libshizuku.so`；
4. 安装 `.dev` APK，确认 `org.lsposed.lsprivilege.dev` 已安装，启动 Shizuku；
5. 启动 LSPrivilege，等待 `Shizuku 已就绪` 和 `执行`，点击执行并处理
   `始终允许` 弹窗；
6. 等待 W2/handoff 结果：如果设备重启（landing miss panic），回到步骤 1；
   如果 120 秒后仍在线且没有 root，则重启一次做干净尝试；
7. 一旦 native 日志出现 `child is root`、`child uid = 0`、`KernelSU`、
   `ksud` 或 `W2 complete` 等成功标记，**立即停止**并保留当前 root，不重复运行
   exploit。

## 成功后的手动步骤

脚本在 native handoff 成功后会打印：

```text
native log indicates W2/handoff success but su check failed; stopping for inspection
LOOP COMPLETE after attempt N
```

这时 KernelSU LKM 已经加载，但 adb shell 还可能是 `uid=2000(shell)`，`su` 也可能
还不在 PATH 中。这是正常的：还需要让 KernelSU 管理器把 root 暴露给 adb/shell。

1. 打开手机上的 **KernelSU 管理器**，确认主页显示 `LKM` / `工作中 [越狱模式]`；
2. 进入 **设置**，打开 **以 Root 权限运行 adbd 守护进程**；
   确认 **传统 SU 命令支持** 处于启用状态（默认启用）；
3. 保持 USB 连接，在电脑上验证：

   ```powershell
   adb shell id
   adb shell su -c id
   ```

   两条命令都应返回：

   ```text
   uid=0(root) gid=0(root) ... context=u:r:ksu:s0
   ```

4. 成功后**不要再运行 exploit**。如果脚本打开了飞行模式，可以手动恢复：

   ```powershell
   adb shell cmd connectivity airplane-mode disable
   adb shell svc wifi enable
   ```

   恢复网络不会丢掉当前 boot 的 root。

如果脚本直接打印 `ROOT ACQUIRED` 并给出 `su id`，说明 `/system/bin/su` 和
adbd root 已经可用，可以跳过第 2 步的手动开关。

## 日志

- 脚本日志：`%TEMP%\lsprivilege-retry-loop.log`（可用 `-LogPath` 修改）；
- 每次尝试拉取的 native 日志：`%TEMP%\lsprivilege-native-attempt-<n>.log`；
- 设备端 native 日志：`/data/local/tmp/lsprivilege/.lsprivilege_native.log`；
- 设备端 App/Shizuku 调试目录：
  `/storage/emulated/0/Download/lsprivilege-debug-log/<时间>/`
  （包含 App 日志、`profile.conf`、`profile.bin`、`ksu.log`、`pstore` 等）；
- 之前的 kernel panic 在设备 `/data/system/dropbox/SYSTEM_LAST_KMSG@*.txt.gz`
  （pstore 也可能保留最近一次 panic）。

日志可能包含设备路径和调试信息；分享前请自行检查并清理。

## 已知限制与风险

- **landing miss / panic**：同一构建和 profile 可能在 W1/W2 阶段发生
  `rb_insert_color` 或 `rt_mutex_adjust_prio_chain` panic 并重启。A201SO 的
  设备 gate 就是在 4 次 landing miss panic 后的第 5 次尝试成功的；脚本会按
  上述逻辑重试。不要仅凭一次 panic 判断代码问题，先看当次日志。
- **每次 root 都只对当前 boot 有效**。重启后需要重新运行脚本，并按“成功后”的
  步骤再次确认/打开 KernelSU 的 adbd-root 设置；这不是固定 root。
  BL 解锁、分区刷写等真正持久化方式不在本脚本范围内。
- 脚本依赖 USB/ADB 和 Shizuku；每次重启后都需要重新启动 Shizuku（脚本会自动
  通过 ADB 启动）。
- 脚本会临时切换飞行模式/WiFi/蓝牙，可能重启设备；执行期间不要手动操作手机
  或拔线。
- 必须传入 `.dev` APK。脚本在安装后会检查
  `org.lsposed.lsprivilege.dev`；如果不匹配会中止，但请勿故意传入官方
  `org.lsposed.lsprivilege` APK，官方版应保留。
- 若 App/管理器 UI 文字或布局更新，`Ensure-Ready` 的标签或 `执行` 的兜底坐标
  `548,2303` 可能需要同步调整。

## 已验证的运行

2026-12-16 的 A201SO 5.10.198 设备 gate（commit `8fa1551`）使用同一流程在第 5
次尝试成功：W1 SELinux permissive、W2 `child uid = 0`、`[+] child is root!`、
`KernelSU ready`；随后在 KernelSU 管理器打开 adbd-root 设置后，`adb shell id`
和 `su -c id` 均为 root。失败/panic 的详细栈和日志见
[device gate 记录](../../docs/analysis/device-gates/5.10.198-a201so-flat-waiter.md)。
