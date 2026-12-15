# 踩坑记录与定位方法

这份文档记录的是搭建过程中真实遇到的故障、当时的判断依据和最终解法。排查时建议先跑 `doctor.sh`，它会按同样的分层给出结论。
设计背景与约束见 [context.md](context.md)。

## 先看四类现象怎么分

| 现象 | 含义 | 优先查 |
|---|---|---|
| `Connection refused` | 端口没人监听 | `sshd` 没启动 |
| `timed out` | 端口在监听但不回应 | Termux 被系统冻结（或 sshd 卡死） |
| `认证失败` / `Permission denied` | sshd 正常，密码或用户名不对 | 两边密码不一致 / 用户名错 |
| `rish` 报 `Request timeout ...` | Shizuku 连接断了 | 重启 Shizuku（应用级权限可能仍正常） |

---

## 1. Shizuku：服务活着，但 `rish` 超时

**现象**：`ps -A | grep shizuku_server` 能看到进程、`android_shell_exec` 之类的应用级通道也正常，
但 `rish -c 'id -u'` 每次报：

```
Request timeout. The connection between the current app (...) and Shizuku app may be blocked by your system.
```

**判断**：已排除版本问题——本地 `~/.shizuku/rish_shizuku.dex` 与 APK 里 `assets/rish_shizuku.dex` 的 sha256 完全一致。
症状与"系统冻结了 Shizuku"一致。

**处理**：重启一次 Shizuku 服务（无线调试方式需要重新配对启动），并把本应用和 Shizuku 都设为「不限制电池」。
**不要反复重试**，也不要靠重装 `rish` 文件。这个问题在闲置很久后最容易出现，**并不稳定**，属于已知局限。

**排查备忘**：`rish` 脚本要求本应用有 Shizuku 授权；授权列表在 Shizuku 应用里开关。

## 2. `rish` 报找不到 dex / Android 14+ 的可写 dex

```
Error: Cannot find ... rish_shizuku.dex
```
或加载时报 dex 可写。

**处理**：`~/.shizuku/rish_shizuku.dex` 必须 `chmod 400`（Android 14+/SDK 34+ 要求不可写），`rish` 脚本 `chmod 700`。
`install.sh` 会设好；`doctor.sh` 会检查。

## 3. 别把 Termux 的 openssh 装进 DSH 的前缀

在 DSH 的环境里 `apt install openssh` 会装成功但 `dpkg --configure` 报错；
`dpkg -L openssh` 一看，文件全指向 `/data/data/com.termux/...` —— 包把 prefix 硬编码了。
**不要硬修**，删除后改用 Node 的 `ssh2` 写一个客户端（本仓库的 `termux-ssh`）。

## 4. Termux 的 `sshd` 起不来：`libcrypto.so.4 not found`

```
CANNOT LINK EXECUTABLE "sshd": library "libcrypto.so.4" not found
```
是 openssh 与 openssl 的版本错位（sshd 要 `libcrypto.so.4`，装的 openssl 只提供 `.3`）。

**处理**（按顺序）：
1. `pkg install -y openssl`，再试 `sshd`；
2. 还不行 `pkg upgrade -y`；
3. 或 `pkg install --reinstall openssh -y`。

## 5. `sshd` 进程在，但 SSH 超时

`pgrep -f sshd` 有输出、TCP 也能连上，但客户端等不到 SSH banner → 超时。
**这是 Termux 被系统冻结**：socket 还在内核，进程没人调度。

**处理**：Termux 里 `termux-wake-lock`（没有就 `pkg install -y termux-tools`）；或关闭 Termux 的电池优化。
另外先确认 Termux 在前台时是否正常，能快速区分"冻结"和"配置错"。

## 6. 密码这条线（最容易来回）

- **Termux 的 `passwd`（`termux-auth`）只要求新密码两遍，不校验旧密码**，且从 stdin 读输入；
  所以 `printf '%s\n%s\n' "$PW" "$PW" | passwd` 可以非交互改密 —— 靠这个才把"必须键盘打字"去掉了。
- **不要用 `am start` + `input text` 注入键盘**：实测 Termux 拿到焦点后注入的字经常不落地（时序/焦点问题），
  且出错时脚本若不打印就表现为"卡住"。
- 改了 Termux 里的密码，就要同步 `~/tools/termux-ssh/password`（600，且不要带换行；客户端会 trim）；
  顺序上容易遇到"文件改了但 Termux 里没改"或反过来 → 症状都是 `认证失败`。
- 用户名必须匹配：`~/tools/termux-ssh/user` 是 `u0_aXXX`，由 `dumpsys package com.termux` 的 `userId=10XXX` 换算
  （`u0_a` + (uid-10000)），**每台设备不同**。

## 7. `sshd` 自启：`termux-services` 的 `down` 文件

- `openssh` 包自带服务定义在 `$PREFIX/var/service/sshd/`，但默认有 `down` 文件 = 不自启。
- `rm -f $PREFIX/var/service/sshd/down` 才是开启；`sv-enable sshd` 本质也是删它并 `sv up`。
- `runsvdir -P $PREFIX/var/service` 需要由登录 shell 的 `$PREFIX/etc/profile.d/start-services.sh` 启动；
  远程 SSH 会话里手动起的话要 `setsid nohup` 否则随会话退出。
- 若已经手动跑着一个 `sshd`，服务版会 `Bind to port 8022 ... Address already in use`；
  此时只杀那个 `ppid=1`、没有 `-D` 的 sshd daemon（**不要杀 `sshd-session` 子进程**，那会掐断当前连接），
  runsv 会自动拉起 `sshd -D -e`。
- 设备重启后 Termux 本身不会启动（要 Termux:Boot 才行），所以"自启"只覆盖"Termux 打开着"的情况。

## 8. `/sdcard` 上 shell 写的文件，其他 App 看不见

DSH 的 bash 直接写 `/sdcard/Download/foo.zip` 成功，但文件管理器/相册/小米互传的文件选择器搜不到，
搜索框返回「没有找到相关文件」。**原因是 MediaStore 没给这个文件建索引**（应用级写路径不触发索引）。
另：`find /sdcard ...` 找不到东西不一定是权限问题 —— `/sdcard` 是符号链接，`find` 默认不跟随。
要看真实目录用真实路径 `/storage/emulated/0/...`。

工作区外的文件删除也会被安全策略拦（`rm -rf` 工作区外），需要用户明确同意或换渠道。

## 9. 权限边界：为什么有些事做不到

- Android 11+：shell（uid 2000）读不了别的 App 的私有目录（`ls /data/data/com.termux` → Permission denied），
  所以不能"用 rish 直接进 Termux"。
- 不要用 proot/chroot 去"凑"，嵌套会引入新问题；SSH 才是正路。
- 生成 SSH 密钥对时曾被安全策略按「敏感路径」拒绝；所以本仓库走密码认证。
  若之后要换密钥：在 Termux 里 `ssh-keygen`，私钥落到 DSH home（600），公钥追加到 Termux 的 `~/.ssh/authorized_keys`。
- 某些只读工具接口（如 `android_shell_exec` 的白名单）不接受 `dumpsys`、`find` 等；需要任意命令就用 `rish -c`。

## 10. 端口与环境

`termux-ssh` 默认连 `127.0.0.1:8022`；可用环境变量覆盖：`TERMUX_HOST` / `TERMUX_PORT` / `TERMUX_USER` /
`TERMUX_SSH_PASSWORD` / `TERMUX_SSH_KEY` / `TERMUX_SSH_TIMEOUT` / `TERMUX_SSH_CONFIG`。
退出码：`78` 缺凭据、`69` 连接被拒、`77` 认证失败、`124` 超时。
