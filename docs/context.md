# 背景、约束与设计取舍

README 讲“怎么用”；这份文档讲“为什么这样设计、验证过什么、还有哪些没解决”。排障见
[troubleshooting.md](troubleshooting.md)。

## 1. 起点与目标

DeepSeek Harness（DSH）以 App 形式运行在 Android 上，agent 默认只有一条执行通道：`bash`，即 App 包内自带的
Termux 前缀。它在文件操作、脚本和构建上够用，但有两件事做不到：

1. **系统级操作**：`pm`、`am`、`settings`、`cmd`、`dumpsys` 等需要 adb 权限的命令；
2. **进入用户真正在用的那个 Termux**（`com.termux`）——它的 home、已装包和配置都在另一个 App 的私有目录里。

目标是在**不 root、不改 ROM、不绕过 Android 权限模型**的前提下补上这两条按需通道，并让 agent 知道：何时该用哪条、
什么操作必须先问用户。

非目标：

- 提权成默认行为（默认仍走 `bash`）；
- 把 Shizuku 的二进制打进仓库；
- 免密或自动登录到 Termux；
- 接管系统代理或网络配置（那是另一个独立工具的事，不在本仓库）；
- 替代 Android 的安全边界，或做 proot/chroot 嵌套。

## 2. Android 上的约束

### 2.1 三套身份，互不相通

| 身份 | 典型 uid | 能做什么 | 不能做什么 |
|---|---|---|---|
| DSH App | `u0_aNNN`（如 u0_a217） | 读写自己沙箱与共享存储、跑自带的 node/npm | `pm` / `am` / `settings` 等 adb 级命令；读其它 App 私有目录 |
| adb shell | 2000（`shell`） | 系统级命令、`dumpsys`、`input`、`settings` | 读 `/data/data/<App>/`（Android 11+ 私有目录隔离） |
| 用户 Termux | `u0_aMMM`（如 u0_a249） | 用户 Termux 的 home、已装包、脚本 | 系统级命令；读 DSH 或其它 App 的私有目录 |

“提权”在这里指**换一个身份执行**，不是给同一个进程加权限。每条通道各有自己的 `$HOME` 和 uid，所以不存在“一条通道能顺带干完所有事”的情况。

### 2.2 Shizuku 能给的权限

Shizuku 通过无线调试或连接电脑时的 adb 授权，拿到 ADB 级别的权限，再把其中一部分能力借给获授权的 App。
`rish` 是它随 APK 提供的远程 shell 小工具：脚本 + `rish_shizuku.dex`，通过绑定 Shizuku 服务以 shell（uid 2000）执行命令。
它不 root，也不需要把 App 变成系统应用。

### 2.3 为什么 rish 的 shell 不能直接进 Termux

UID 隔离：shell（uid 2000）对 `/data/data/com.termux` 没有读权限（`ls` 会 `Permission denied`）。
想以 Termux 的身份执行，只能从 Termux 自己里面开一个入口；可选的干净方案就是它自带的 `sshd`，走 `127.0.0.1:8022`。

### 2.4 为什么不用现成的 ssh 客户端

- 把 Termux 的 `openssh` 包装进 DSH 的 Termux 前缀会失败：包里的路径硬编码在 `/data/data/com.termux/...`，
  `dpkg --configure` 过不去，装完也不能用。
- DSH 自带的 node 环境里没有 `ssh` 二进制，但可以 `npm install ssh2`。
- 因此本仓库用纯 JS 的 `ssh2` 写了一个约 60 行的客户端 `termux-ssh`。它只依赖 node 和 npm 包，不关心 Termux 的包布局。

### 2.5 Android 14+ 对可写 dex 的限制

加载 `rish_shizuku.dex` 时如果文件可写，系统会拒绝（SDK 34+）。所以 dex 必须 `chmod 400`，`rish` 脚本 `chmod 700`。
`install.sh` 每次都设，`doctor.sh` 会检查。

## 3. 通道一：Shizuku + `rish`

`install.sh` 的 1/5 步做三件必须手工处理的事：

1. **提取**：从本机已装 Shizuku APK（包名 `moe.shizuku.privileged.api`）的 `assets/` 取出 `rish` 和 `rish_shizuku.dex`，放进 DSH 的 `~/.shizuku/`。
   仓库不携带这两个文件，避免再分发与版本错配。
2. **绑定包名**：`rish` 脚本里的 `RISH_APPLICATION_ID` 默认是 `PKG` 占位符，必须换成调用方 App 的包名
   （由 `$PREFIX` 推断，或用 `DSH_PACKAGE` 覆盖）。否则 Shizuku 不认这个调用方。
3. **权限**：`rish` 700，dex 400。

然后在 `$PREFIX/bin/rish` 放一个包装器（`exec ~/.shizuku/rish "$@"`），让 agent 直接敲 `rish -c '...'`。
APK 的查找顺序：`SHIZUKU_APK` 环境变量 → 用已有的 `rish` 反查 `pm path` → 报错并提示手动指定。

`rish` 的已知不稳定：闲置较久后偶尔报 `Request timeout ... may be blocked by your system`，但 Shizuku 服务进程和应用级权限都正常。
已排除 dex 版本不一致（本地 dex 与 APK 内 `assets/rish_shizuku.dex` 的 sha256 一致）和授权缺失；
重启 Shizuku 服务、把本应用与 Shizuku 设为「不限制电池」能暂时恢复。根因尚未定位，详见 troubleshooting 第 1 节。

## 4. 通道二：用户 Termux + `sshd` + `ssh2`

### 4.1 为什么是 SSH

用户 Termux 里本来就常驻 `sshd`；它已经是 Termux 自家进程，能以 Termux 的 uid 执行命令，不需要 root，也不需要额外授权。
客户端从 `127.0.0.1:8022` 连入，认证用密码。

### 4.2 包装器与凭据文件

`~/.shizuku/rish` 和 `~/tools/termux-ssh/` 都在 DSH 的 home 里；SSH 密码存在 `~/tools/termux-ssh/password`（600），
用户名存在 `~/tools/termux-ssh/user`（600）。`$PREFIX/bin/termux-ssh` 包装器会把 password 读进 `TERMUX_SSH_PASSWORD`
再执行客户端，所以 agent 直接调用时不需要自己处理密码。

客户端可用的环境变量：`TERMUX_HOST`、`TERMUX_PORT`、`TERMUX_USER`、`TERMUX_SSH_PASSWORD`、`TERMUX_SSH_KEY`、
`TERMUX_SSH_TIMEOUT`、`TERMUX_SSH_CONFIG`。退出码：`78` 缺凭据、`69` 连接被拒、`77` 认证失败、`124` 超时。

用户名不是“写死的”：每台设备上 `com.termux` 的 uid 不同。`install.sh` 用 `rish` 执行
`dumpsys package com.termux`（或 `pm list packages -U`）取出 `userId=10XXX`，按 `u0_a` + `(uid - 10000)` 写入 `user` 文件。

### 4.3 为什么密码要那样改

`termux-auth` 的 `passwd` 只要求新密码两遍、不校验旧密码，并且从 stdin 读 —— 这给了非交互改密的入口：

```sh
printf '%s\n%s\n' "$PW" "$PW" | passwd
```

但第一次设置密码不行：那时 SSH 还不通，也没法从外部注入（实测 `am start` + `input text` 注入 Termux 不可靠）。
所以**首次必须由用户在 Termux 里手动 `passwd`**；之后 `scripts/set-termux-password.sh` 可以生成新随机密码、通过
SSH 管道改密、同步 password 文件，并用 `AUTH-OK` 验证。该脚本只接受 `[A-Za-z0-9_-]` 字符。

### 4.4 为什么用 termux-services 做 sshd 自启

`openssh` 包里带了 runit 服务定义 `$PREFIX/var/service/sshd/`，但默认带一个 `down` 文件（表示不自启）。
删掉 `down` 后，登录 shell 会被 `$PREFIX/etc/profile.d/start-services.sh` 启动的 `runsvdir -P $PREFIX/var/service` 拉起服务。
细节：

- `rm -f $PREFIX/var/service/sshd/down` 才是启用；`sv-enable sshd` 本质也是删它并启动。
- 远程 SSH 会话里手动起 `runsvdir` 需要 `setsid` / `nohup`，否则随会话退出。
- 若已手动跑着一个 `sshd`，服务版会 `Bind to port 8022 ... Address already in use`。应只杀 `ppid=1`、不带 `-D` 的那个
  sshd daemon，**不要杀 `sshd-session` 子进程**（会掐断当前连接）；之后 runsv 会自动拉起 `sshd -D -e`。
- 设备重启后 Termux 本身不会启动（要 Termux:Boot 才行），所以“自启”只覆盖“Termux 已经被打开”的情况。

### 4.5 代价与暴露面

`sshd` 默认监听 `0.0.0.0:8022`，同一 Wi-Fi 下的设备可达。只在本地用时建议在 `$PREFIX/etc/ssh/sshd_config` 里加
`ListenAddress 127.0.0.1`。仓库不改动用户现有配置。密码认证、20 位随机密码、文件权限 600，是当前的折中。

## 5. 凭据与 agent 安全约定

### 5.1 凭据策略

- 每台设备独立生成 20 位随机密码（`crypto.randomBytes(15).toString('base64url')`），写 `~/tools/termux-ssh/password`（600）。
- `install.sh` 幂等：已有 password 不覆盖；重新安装不会让旧配置失效。
- 密码、用户文件、`.shizuku/`、`node_modules/` 都在 `.gitignore` 里；仓库不含任何凭据、token 或设备 uid。
- 发布到 GitHub / AtomGit 的 token 由用户提供，只在本机命令行使用，不进仓库、不写进 README 或脚本。
- `install.sh` 结束时会打印密码，因为 Termux 侧第一次 `passwd` 要输入它。介意的话可在设置完密码后自行轮换。

### 5.2 agent 的权限约定

用户给出的长期规则原话：**“只是告诉 Agent 有这个权限，在必要时可以使用，危险操作前一定要找我确认”。**
这条规则被写成 `share/AGENTS.section.md` 并追加进 `~/.dsh/AGENTS.md`，因此对所有 DSH 会话生效：

- 能达成目的就不提权：普通任务用 `bash`，不为了省事用 `rish` 或 `termux-ssh`。
- 有破坏性、不可逆或影响系统行为的操作，必须先说明会改什么、后果是什么，等用户同意。清单包括：
  删除或覆盖用户数据；`pm uninstall` / `pm clear` / `pm disable` / 停用组件；杀进程；`svc power`；重启或关机；
  改 `settings`、网络或代理；在 `com.termux` 里删包、删 home 内容、改 sshd 配置或 `authorized_keys`；
  任何 `git push`、推送、发布、花钱操作。
- 读操作（`ls`、`cat`、`pm list`、`dumpsys`、`settings get`）可以直接做。
- 拿不准是否算破坏性，就先问。

为什么这么谨慎：装完以后 agent 手里同时有 uid 2000（系统 shell）和用户 Termux 的完整环境，这是一组真实且有破坏力的能力。
“按需使用 + 破坏性操作先确认”是配置本身的组成部分，不是附加说明。

## 6. 幂等安装与跨设备迁移

`install.sh` 被设计成可以在同一台设备上反复运行、也可以装到新设备：

| 步骤 | 已存在时 | 不存在时 |
|---|---|---|
| rish 文件 | 保留 | 从 APK 提取、改包名、设权限 |
| 包装器 | 覆盖为最新版本 | 创建 |
| termux-ssh 工具与依赖 | 复制最新文件；依赖在则跳过 npm | 复制并安装 |
| password | 保留 | 生成随机密码 |
| user | 重新探测并写入 | 重新探测；探测失败则提示 |

这套流程在一台小米平板上成型，然后在另一台小米手机上复现。两台设备的 `com.termux` uid 不同、各自生成独立密码，
但脚本和仓库内容完全一致；`user`、`password` 这些设备相关的值都由安装时的探测/生成产生，不进仓库。

为了能安全试装，`install.sh` 支持 `BRIDGE_HOME=/tmp/test` 把 home 指到临时目录、`PREFIX` 指到别处。
测试时做过：临时 HOME/PREFIX 下跑完整安装流程，提取、包装器和 `npm install` 成功；那次环境里 `rish` 连接超时，
所以第 5 步的 uid 探测只给出了警告（脚本设计为这一步失败不中断安装）。真实设备上补跑即可。

迁移时真正需要用户介入的只有：Termux 侧第一次 `passwd`，以及（可选）让 sshd 随 Termux 自启。其余都是脚本可重复的。

## 7. 验证记录

以下为写这份文档时的实际环境（2026-12）：

| 项 | 值 |
|---|---|
| 设备 A | Xiaomi 23046RP50C（Pad 6 Max 14，liuqin），Android 15 / SDK 35 |
| 设备 A 的 DSH | `com.dsharnessmobile.shell` 0.2.2-rc.3，Node v24.18.0 |
| 设备 A 的 Shizuku | 13.5，无线调试启动，已授权 DSH |
| 设备 B | 另一台小米手机（同套脚本复现安装） |

验证过的内容：

- `bash`：DSH 沙箱可写，能跑 node/npm。
- `rish -c 'id -u'`：Shizuku 连接正常时返回 2000；`rish` 超时现象与 troubleshooting 第 1 节一致。
- `termux-ssh 'id -u'`：返回 Termux 的 uid；`echo` 探针正常；认证失败/拒绝连接/超时三类错误能被 `doctor.sh` 区分。
- `install.sh` 在真实设备安装成功；在临时 `BRIDGE_HOME` / 临时 `PREFIX` 下试装通过（提取、包装器、`npm install` 正常；
  当时 `rish` 连接超时，第 5 步 uid 探测只给出警告）。幂等性由代码保证（已有 password 不覆盖、已有 rish 不重装），
  尚未单独做重复安装的端到端记录。
- “通过 SSH 管道改密”在设备上确认可用（`passwd` 读 stdin）；`scripts/set-termux-password.sh` 封装了该流程，
  尚未单独做端到端执行记录。
- `sshd` 由 termux-services / runsv 托管（`sv status sshd` 为 run）；手动 daemon 与服务版的 8022 端口冲突及处理方式已确认。
- `doctor.sh` 在设备 A、B 上运行，给出分层诊断；运行时 rish 一项因超时未通过，其余项通过。
- 仓库发布：GitHub（`GrayGhost0827/dsh-android-bridge`）与 AtomGit（`GrayGhost/dsh-android-bridge`），使用用户提供的访问令牌。

未验证：

- 其它 Android 版本（尤其 Android 13 及以下）、其它厂商 ROM、root 方式启动的 Shizuku；
- 非小米设备上的 `dumpsys` 输出格式差异（uid 探测有 `pm list packages -U` 兜底）；
- 密钥认证路线（见 8.5）；
- `install.sh` 在 `SHIZUKU_APK` 未显式给出、且之前从未装过 `rish` 的冷启动场景：此时无法用 `rish` 反查 APK 路径，需手动传
  `SHIZUKU_APK`。这是文档里写明的步骤，但属于未自动化的边界。

## 8. 已知问题与未决项

1. **`rish` 超时的根因**：证据是应用级 Shizuku 能力正常、dex sha256 与 APK 内一致、重启服务可恢复。可能和系统对后台连接的回收/电池限制有关，
   但抓 logcat 需要 adb 级权限，恰好是断掉的那条通道；尚无定论。缓解：重启 Shizuku、对本应用和 Shizuku 关闭电池优化。
2. **设备重启后 Termux 不自动启动**：要开机自启需 Termux:Boot；本仓库不内置。
3. **首次密码必须人工**：因为那时 SSH 还不通。可通过 `scripts/set-termux-password.sh` 在之后轮换。
4. **没有自动化测试**：`doctor.sh` 是主要自检；涉及系统权限的环节很难在 CI 里模拟。
5. **密码认证而非密钥**：最初搭建时生成 SSH 密钥对曾被工具安全策略按“敏感路径”拒绝，于是选了密码路线。后续可改为密钥：
   Termux 里 `ssh-keygen`，私钥放 DSH home（600），公钥追加到 Termux 的 `~/.ssh/authorized_keys`。
6. **`sshd` 监听 0.0.0.0**：默认如此，仓库不改用户配置；需要时加 `ListenAddress 127.0.0.1`。
7. **`/sdcard` 上的文件发现**：DSH 的 bash 直接写 `/sdcard/...` 后其他 App（文件管理器/相册）未必能搜到，因为没有触发 MediaStore 索引；
   `find /sdcard` 也因 `/sdcard` 是符号链接而不跟随。这与本仓库的通道无关，但属于搭建/交付过程中真实踩过的坑，记录在 troubleshooting。
8. **主机工具的安全策略**：某些只读工具接口带白名单（`dumpsys`、`find` 会被拒），工作区外的 `rm -rf` 会被拦。
   需要任意命令时用 `rish -c`；工作区外删除应走用户确认或换渠道。

## 9. 卸载与回滚

以下命令**手工执行**，没有随仓库分发卸载脚本。删除前先确认这些文件/目录确实是本仓库创建的
（特别是 `~/.shizuku`、`~/tools/termux-ssh` 之前可能已手工配置过）。

### DSH 侧（在 `bash` 里）

```sh
# 1. 包装器
rm -f "$PREFIX/bin/rish" "$PREFIX/bin/termux-ssh"

# 2. rish 文件与 termux-ssh 配置/依赖
rm -rf "$HOME/.shizuku" "$HOME/tools/termux-ssh"

# 3. 从全局约定里移除本仓库追加的段落（手动编辑，删掉从
#    "# 本机环境约定" 开始到"排查备忘"结束的那一段，或只保留你自己的内容）
```

### Termux 侧（在 Termux App 里）

```sh
# 停止 sshd
sv down sshd                    # 装了 termux-services（runsv）时
# 或者（没有 termux-services 时，注意会断开当前 SSH 会话）：
# pkill -x sshd

# 如装了 termux-services，可把 down 文件加回来自动启动；之后想彻底移除再卸载该包
mkdir -p $PREFIX/var/service/sshd && touch $PREFIX/var/service/sshd/down

# 可选：把 Termux 密码改回你原来的；termux-auth 的 passwd 不校验旧密码
passwd
```

不需要（也不建议）为了这件事卸载用户自己的 Termux 或删除它的 home。若当初为 sshd 装有 `termux-services`，
可按需 `pkg uninstall termux-services` —— 但先确认没有其它服务在用它。

### Shizuku 侧

在 Shizuku App 里撤销对本 DSH 应用的授权。无线调试启动的 Shizuku 若不再需要，可在设置中停止无线调试。

## 10. 文件与数据位置

| 路径 | 说明 |
|---|---|
| `~/.shizuku/rish`、`~/.shizuku/rish_shizuku.dex` | 从 Shizuku APK 提取的运行时（DSH home 下，权限 700/400） |
| `$PREFIX/bin/rish`、`$PREFIX/bin/termux-ssh` | 包装器 |
| `~/tools/termux-ssh/termux-ssh.mjs` | SSH 客户端 |
| `~/tools/termux-ssh/package.json`、`node_modules/` | 依赖 |
| `~/tools/termux-ssh/user` | Termux 用户名（`u0_aXXX`，600） |
| `~/tools/termux-ssh/password` | Termux SSH 密码（600） |
| `~/.dsh/AGENTS.md` | 追加的全局 agent 约定 |
| Termux：`$PREFIX/var/service/sshd/` | runit 服务定义；有 `down` 文件则不自启 |
| Termux：`~/.termux_authinfo` | termux-auth 保存的加密密码；不要手工编辑 |
| Termux：`$PREFIX/etc/ssh/sshd_config` | sshd 配置（仓库不改） |
| 端口 | `127.0.0.1:8022`（sshd）、本地回环 |

## 11. 参考

- Shizuku：<https://github.com/RikkaApps/Shizuku>
- Termux Wiki：<https://wiki.termux.com/>
- termux-services：<https://wiki.termux.com/wiki/Termux-services>
- ssh2（Node）：<https://github.com/mscdex/ssh2>
