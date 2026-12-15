# dsh-android-bridge

让 **DeepSeek Harness（DSH）** 在 Android 上多出两条可用的执行通道：Shizuku 的 adb 级 shell，以及用户自己那套 Termux。
装完之后 agent 有"三种身份"，在需要的时候才提权；日常仍然走 DSH 自带的那个 Termux 环境。

> 这不是"给 Termux 提权"——三条通道互相独立，各有各的 uid、各有各的 `$HOME`。提权是**选择**，不是默认。

## 为什么是三条通道

在 Android 上，一个 App 能拿到的权限是分层的，而且彼此隔离：

```
                    ┌──────────────────────────────────────────────┐
  agent 的一次调用 → │ 1. bash         DSH 自带 Termux（应用自己的 uid）│ 日常：读写文件、跑脚本、装依赖
                    │ 2. rish -c      Shizuku 远程 shell（uid 2000） │ 系统级：pm / am / settings / dumpsys
                    │ 3. termux-ssh   用户自己装的 Termux（另一个 uid）│ 用用户的 Termux home 和已装包
                    └──────────────────────────────────────────────┘
```

**为什么不能只留一条？**

- DSH 自带环境是应用私有目录里的 Termux 前缀，它动不了系统（`pm`、`settings` 那些），也不是用户平时用的那个 Termux。
- Android 11+ 的 UID 隔离让 shell（uid 2000）读不了别的 App 的私有目录，所以"让 shell 直接进 Termux"行不通。
- 想以用户 Termux 的身份执行，只能从 Termux 自己里面开一个入口 —— `sshd` + SSH 是能干这事、又不需要 root 的最短路径。

**为什么 SSH 客户端自己写？** Termux 的 `openssh` 包把路径硬编码在 `/data/data/com.termux/...`，装进 DSH 的前缀里连 `dpkg --configure` 都过不去；而 DSH 自带的 node 里没有 ssh。所以用 `ssh2`（纯 JS）写一个 60 行的客户端 `termux-ssh`，走 `127.0.0.1:8022`、密码认证。这比"装个 ssh 命令"省事，也不依赖 Termux 的包布局。

**为什么 `rish` 要自己配？** Shizuku 提供了 `rish` + `rish_shizuku.dex` 两个文件，但有三处必须自己处理：脚本里的 `RISH_APPLICATION_ID` 默认是占位符 `PKG`，要换成调用方包名；Android 14+ 要求 dex 不可写（`chmod 400`），否则拒绝加载；`rish` 与 Shizuku 服务之间的连接时常被系统掐掉（见"已知局限"）。

## 仓库内容

```
install.sh                   装 rish / termux-ssh / 包装器 / 凭据（幂等）
doctor.sh                    自检三条通道 + sshd 服务状态
scripts/
  set-termux-password.sh     通过已通的 SSH 重设 Termux 密码并同步（管道喂 passwd）
tools/termux-ssh/
  termux-ssh.mjs             Node ssh2 客户端（读 ~/tools/termux-ssh/{user,password}）
  package.json / lock        ssh2 依赖
share/
  AGENTS.section.md          给 agent 的全局说明（三条通道 + 危险操作先确认的规则）
docs/
  troubleshooting.md         这一路踩过的坑与定位方法
```

**不包含**：Shizuku 的 `rish` / `rish_shizuku.dex`（从本机已装 APK 提取，不随仓库分发，避免再分发和版本过期）、任何密码或设备 uid。

## 安装

前提：DSH 已装、Shizuku 已启动并授权本应用、Termux 已安装。

```sh
# 1) 装 DSH 侧
bash install.sh
#    如果自动找不到 Shizuku APK，手动给路径：
#    SHIZUKU_APK=/data/app/.../moe.shizuku.privileged.api-.../base.apk bash install.sh

# 2) 首次配置 Termux（只此一次，需你本人操作）
#    打开 Termux：
#      passwd                # 输入两遍 install.sh 打印出来的密码
#      sshd
#      # 可选：让 sshd 随 Termux 自动起
#      pkg install -y termux-services
#      rm -f $PREFIX/var/service/sshd/down
#      # 此后重开 Termux 即自动拉起（runsvdir + sshd 服务）

# 3) 自检
bash doctor.sh

# 4) 让规则对 DSH 的所有会话生效
cat share/AGENTS.section.md >> ~/.dsh/AGENTS.md
```

## 日常用法

```sh
rish -c 'pm list packages -3'                    # adb 级权限
termux-ssh 'cd ~/projects && python script.py'   # 用户自己的 Termux
```

## 安全模型

- 这三条权限是**按需使用**，不是默认放行；这条规则写进了 `share/AGENTS.section.md`，对 DSH 的所有会话生效。
- 破坏性 / 不可逆 / 影响系统的操作（删数据、`pm uninstall`/`clear`/`disable`、杀进程、改 `settings`、git push 等）必须先经用户确认。清单在 AGENTS 片段里。
- 凭据：每台设备独立生成 20 位随机密码，存在 `~/tools/termux-ssh/password`（600），**不进仓库**。
- 暴露面：Termux 的 `sshd` 默认监听 `0.0.0.0:8022` —— 只在本机 Wi-Fi 内有风险；只用本地的话可以在 `$PREFIX/etc/ssh/sshd_config` 加 `ListenAddress 127.0.0.1`。仓库默认不动用户现有配置。

## 已知局限 / TODO

- `rish` 偶尔（往往在闲置很久后）报 `Request timeout`，Shizuku 服务和应用级权限都还正常，重启 Shizuku 服务可恢复。根因尚未定位（抓 logcat 需要 adb 级权限，恰好是断掉的那条）。
- 设备重启后 Termux 不会自己启动，需要打开一次 Termux；要开机自启需另装 Termux:Boot。
- 首次设置 Termux 密码无法自动化（那时 SSH 还不通），需用户手动 `passwd` 一次。
- 只在 Android 15 / 小米平板与小米手机、Shizuku 13.5、DSH 当前版本上验证过。
- 未附测试；`doctor.sh` 是主要自检手段。

更多细节和踩坑记录见 [docs/troubleshooting.md](docs/troubleshooting.md)。

## License

MIT
