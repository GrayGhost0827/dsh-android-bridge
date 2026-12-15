# 本机环境约定

本机是 Android 设备，有 **三条执行通道**，按需要选用，不要混用。

## 1. `bash` —— 默认（DSH 自带环境，应用自己的 uid）

日常全部用它：文件读写、跑脚本、装依赖、构建。

## 2. `rish -c '<命令>'` —— adb 级 shell（uid 2000）

通过 Shizuku 拿到系统 shell。需要 adb 权限时用：`pm`、`am`、`settings`、`cmd`、`svc`、`dumpsys`、`input`、`wm`。

```sh
rish -c 'pm list packages -3'
```

`rish` 报 `Request timeout ... may be blocked by your system` 时：Shizuku 服务还活着、应用级权限也正常，
但 rish 这条连接断了 —— 重启一次 Shizuku 服务，并把本应用和 Shizuku 都设为「不限制电池」。
**不要反复重试**，先确认 Shizuku 是否在跑（`ps -A | grep shizuku_server`）。

## 3. `termux-ssh '<命令>'` —— 用户自己的 Termux（uid 见 `~/tools/termux-ssh/user`）

要在**用户 Termux 的 home 和已装包**里执行时用（`$HOME=/data/data/com.termux/files/home`）。

```sh
termux-ssh 'cd ~/projects && python script.py'
```

认证走本机密码文件 `~/tools/termux-ssh/password`，不需要你介入。
- 报 `127.0.0.1:8022 拒绝连接` → Termux 的 `sshd` 没在跑。装有 termux-services 时，打开 Termux 即可；
  否则请用户在 Termux 里执行 `sshd`。
- 报 `认证失败` → Termux 里的密码与 password 文件不一致，用 `scripts/set-termux-password.sh` 重设（需先 SSH 能通）。
- 报 `超时` → Termux 被系统冻结，在 Termux 里跑 `termux-wake-lock`，或关掉 Termux 的电池优化。

## 安全规则（重要）

用户明确要求：**这些权限只是「在必要时可用」，不是默认放行。**

- 能达成目的就不提权：普通任务用 `bash`，不要为了省事就上 `rish` 或 `termux-ssh`。
- **任何有破坏性、不可逆或影响系统行为的操作，必须先征得用户同意**，说明会改什么、后果是什么，等用户点头再执行。包括但不限于：
  - 删除或覆盖用户数据（`rm -rf`、覆盖文件、清空目录）
  - `pm uninstall`、`pm clear`、`pm disable`/`disable-user`、停用系统组件
  - 杀进程、`svc power`、重启/关机、改 `settings`、改网络或代理配置
  - 在 `com.termux` 里删包、删 home 内容、改 `sshd` 配置或 `authorized_keys`
  - 任何 git push / 推送 / 发布 / 花钱的操作
- 读操作（`ls`、`pm list`、`dumpsys`、`settings get`、`cat`）可以直接做。
- 拿不准是否算破坏性，就先问。

## 排查备忘

- 先用 `doctor.sh` 自检，比逐条猜快。
- `ps -A | grep shizuku_server` 看 Shizuku 是否在跑；设备重启后需重新启动 Shizuku，`rish` 文件不用重配。
- `rish` 报 `Cannot find ... rish_shizuku.dex`：`~/.shizuku/` 被破坏，重跑 `install.sh`（dex 必须 `chmod 400`）。
- `android_shell_exec` 这类工具可能带只读白名单，`dumpsys`/`find` 之类会被拒；需要任意命令时用 `rish -c`。
- `termux-ssh` 走的是本机回环 `127.0.0.1:8022`，密码只存在本机文件里；不要把密码贴进对话或提交进仓库。
