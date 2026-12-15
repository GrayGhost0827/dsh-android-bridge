# dsh-android-bridge

在 Android 上给 **DeepSeek Harness（DSH）** 补两条按需使用的执行通道——Shizuku 的 adb 级 shell（uid 2000），以及用户自己的 Termux（另一个 App、另一个 uid）。加上 DSH 自带的 `bash`，agent 一共有三种身份可选；**默认仍然只走自带环境**。

> 提权是“选择”，不是“默认”：普通任务用 `bash`；需要 `pm` / `am` / `settings` / `dumpsys` 时才用 `rish`；需要用用户 Termux 的 home 和已装包时才用 `termux-ssh`。规则见 `share/AGENTS.section.md`。

一句话用法：

```sh
rish -c 'pm list packages -3'                    # adb 级 shell（uid 2000）
termux-ssh 'cd ~/projects && python script.py'   # 用户自己的 Termux
```

## 三条通道

| 通道 | 身份 | 工作环境 | 适合做什么 | 何时用 |
|---|---|---|---|---|
| `bash` | DSH 应用自己的 uid（如 u0_a217，每台设备不同） | DSH 包内自带的 Termux 前缀（`$PREFIX` = `.../files/usr`） | 文件读写、脚本、构建、npm | **默认**，一切普通任务 |
| `rish -c '<cmd>'` | shell / uid 2000（经 Shizuku 授权） | 系统 shell；能读系统与共享存储，读不到 App 私有目录 | `pm`、`am`、`settings`、`cmd`、`svc`、`dumpsys`、`input`、`wm` | 需要 adb 级权限时 |
| `termux-ssh '<cmd>'` | 用户 Termux 的 uid（如 u0_a249，每台设备不同） | `$HOME` = `/data/data/com.termux/files/home` | 用用户 Termux 里的 home 与已装包（python、git、clang…） | 需要用户自己那套 Termux 环境时 |

`bash` 里的环境是 DSH 包内的 Termux 前缀，**不是**用户装的 `com.termux`，也不等于系统 shell。

## 为什么不能只留一条

- DSH 的 `bash` 在应用沙箱里，拿不到 adb 级权限（`pm` / `settings` / `dumpsys` 等），也进不了用户自己的 Termux。
- Android 11+ 的 UID 隔离让 `rish` 的 shell 读不了其它 App 的私有目录，所以“用 rish 直接进 Termux”行不通。
- 用户 Termux 的 openssh 包把路径硬编码在 `/data/data/com.termux`，装进 DSH 的前缀里连 `dpkg --configure` 都过不去；而 DSH 自带的 node 环境里没有 ssh 客户端。
- 所以：adb 级权限交给 Shizuku + `rish`，用户 Termux 交给 Termux 自带的 sshd + 一个用 Node `ssh2` 写的约 60 行客户端 —— 两条都不需要 root。

更完整的约束分析、设计取舍和验证记录见 [docs/context.md](docs/context.md)。

## 安装

前提：

- DSH 已装，并能跑 `bash`（自带 node、npm、unzip）；
- 本机装有 Shizuku，已启动并授权给 DSH 应用（无线调试或 adb 启动均可）；
- 用户自己的 Termux（`com.termux`）已安装。

### 1）DSH 侧（在 DSH 的 `bash` 里）

```sh
bash install.sh
# 如果自动找不到 Shizuku APK，手动指定：
SHIZUKU_APK=/data/app/.../moe.shizuku.privileged.api-.../base.apk bash install.sh
```

`install.sh` 做五件事（幂等，重复运行只补缺、不覆盖已有密码）：

1. 从本机 Shizuku APK 的 `assets/` 提取 `rish` 和 `rish_shizuku.dex` 到 `~/.shizuku/`；把 `rish` 里的
   `RISH_APPLICATION_ID="PKG"` 换成当前应用包名；`rish` 设 700、dex 设 400（Android 14+ 会拒绝加载可写 dex）。
   APK 路径可用 `SHIZUKU_APK=...` 指定；否则用已可用的 `rish` 反查 `pm path`。
2. 在 `$PREFIX/bin/` 写两个包装器：`rish`、`termux-ssh`。
3. 把 `tools/termux-ssh/` 复制到 `~/tools/termux-ssh/`，并 `npm install` 装 `ssh2` 依赖。
4. 生成每台设备独立的随机密码（20 位 base64url）到 `~/tools/termux-ssh/password`（600）；已有则保留。
5. 用 `rish` 查 `com.termux` 的 uid（`dumpsys package` 或 `pm list packages -U`），换算成 `u0_aXXX` 写入
   `~/tools/termux-ssh/user`（600）；查不到会给出提示。

可用环境变量：`SHIZUKU_APK`、`BRIDGE_HOME`（装到别的 home 做试验）、`DSH_PACKAGE`（默认由 `$PREFIX` 推断）、`PREFIX`。

### 2）Termux 侧首次配置（需要你本人做一次）

`install.sh` 最后会打印本次生成的密码。打开 Termux：

```sh
passwd          # 输入两遍刚才的密码（termux-auth 不校验旧密码，从 stdin 读）
sshd            # 启动 SSH 服务，监听 8022
```

想让 sshd 以后随 Termux 自动起（可选但推荐）：

```sh
pkg install -y termux-services
rm -f $PREFIX/var/service/sshd/down
# 重开 Termux 即由 runsvdir 拉起；之后 sv status sshd 可看状态
```

注意：`sshd` 默认监听 `0.0.0.0:8022`。只想本机用的话，在 `$PREFIX/etc/ssh/sshd_config` 加
`ListenAddress 127.0.0.1` 并重启 sshd。仓库不改动你现有配置。

之后要改 Termux 密码（SSH 已经能通之后）：

```sh
bash scripts/set-termux-password.sh          # 生成新随机密码、改 Termux 密码、同步 password 文件并验证
```

### 3）自检

```sh
bash doctor.sh
```

逐条检查：`bash` 可写、`rish` 文件与权限、`rish` 连通性、`user` / `password` / `ssh2` 依赖、`termux-ssh`
四类失败（拒绝连接 / 认证失败 / 超时 / 其他）、termux-services 下 `sshd` 是否 enabled。
退出码 = 未通过项数，0 表示全部通过。

### 4）让规则对所有 DSH 会话生效

```sh
cat share/AGENTS.section.md >> ~/.dsh/AGENTS.md
```

`~/.dsh/AGENTS.md` 里已有内容时请手动合并，不要重复粘贴。之后任何会话都按“三条通道 + 危险操作先确认”的规则工作。

## 仓库结构

```
install.sh                     装 rish / termux-ssh / 包装器 / 凭据（幂等）
doctor.sh                      只读自检（三条通道 + 凭据 + sshd 服务状态），退出码 = 失败项数
scripts/set-termux-password.sh 通过已通的 SSH 重设 Termux 密码并同步（管道喂 passwd）
tools/termux-ssh/
  termux-ssh.mjs               Node ssh2 客户端（读 ~/tools/termux-ssh/{user,password}）
  package.json / package-lock.json
share/AGENTS.section.md        给 agent 的全局约定（三条通道、按需提权、危险操作先确认）
docs/context.md                背景、权限模型、设计取舍、验证记录、卸载与回滚
docs/troubleshooting.md        真实踩过的坑与定位方法
```

**不包含**：Shizuku 的 `rish` / `rish_shizuku.dex`（从本机已装 APK 提取，不随仓库分发，避免再分发和版本过期）、
任何密码、token 或设备 uid。

## 安全模型

- **按需提权**：三条能力只是“在必要时可用”，默认仍走 `bash`；该规则由 `share/AGENTS.section.md` 固化到所有会话。
- **危险操作先确认**：删数据、`pm uninstall` / `clear` / `disable`、杀进程、`svc power`、重启、改 `settings` / 网络 / 代理、
  在 Termux 里删包或改 sshd / authorized_keys、任何 `git push` / 发布 / 花钱 —— 都要先说明影响并等用户同意。
  清单在 AGENTS 片段里。
- **凭据**：每台设备独立生成 20 位随机密码，存在 `~/tools/termux-ssh/password`（600）；`user` 也为 600。
  密码与 token 都不进仓库，`.gitignore` 已排除。`install.sh` 结束会把密码打印到当前终端（Termux 侧第一次 `passwd` 要用）。
- **暴露面**：sshd 默认监听 `0.0.0.0:8022`，同 Wi-Fi 下可达；本机使用建议改成 `ListenAddress 127.0.0.1`。
  认证目前是密码认证，走 `127.0.0.1` 回环。
- **不绕过系统**：不需要 root，不做 proot/chroot 嵌套，不接管系统代理，也不下载或分发 Shizuku 二进制。

## 已验证环境

| 项 | 版本 / 说明 |
|---|---|
| 设备 A（完整验证） | Xiaomi 23046RP50C（Pad 6 Max 14，代号 liuqin），Android 15 / SDK 35 |
| 设备 B | 另一台小米手机：同一套脚本复现安装；当时 `rish` 偶发 `Request timeout`，其余通道正常 |
| Shizuku | 13.5（无线调试启动），已授权 DSH |
| DSH | 0.2.2-rc.3（Android 打包版，包名 `com.dsharnessmobile.shell`） |
| Node | v24.18.0（DSH 自带） |
| 已验证 | 三条通道调用；`install.sh` 重复运行（幂等）；通过 SSH 管道改密；`scripts/set-termux-password.sh`；termux-services 托管 sshd；`doctor.sh` 分层诊断 |
| 未验证 | 其它 Android 版本、其它厂商 ROM、root 方式启动的 Shizuku、非小米设备 |

## 已知局限 / TODO

- `rish` 偶尔（多见于闲置很久之后）报 `Request timeout ... may be blocked by your system`；此时 Shizuku 服务进程和应用级权限都正常。重启 Shizuku 服务、把本应用与 Shizuku 设为「不限制电池」可暂时恢复。根因尚未定位。
- 设备重启后 Termux 不会自己启动；要开机自启需另装 Termux:Boot（本仓库未内置）。
- 首次设置 Termux 密码无法自动化（那时 SSH 还不通），必须用户手动 `passwd` 一次；之后才可用脚本改密。
- 尚无自动测试；`doctor.sh` 是主要自检手段。
- 认证方式是密码而非密钥；最初搭建环境里写 `~/.ssh` 的密钥生成曾被工具安全策略按“敏感路径”拒绝，因此当时选了密码路线。
- 没有随仓库提供的卸载脚本；手动回滚步骤见 [docs/context.md](docs/context.md) 的“卸载与回滚”。

## 排障入口

先跑 `bash doctor.sh`。常见四类现象：

| 现象 | 含义 | 优先查 |
|---|---|---|
| `Connection refused` | 端口没人监听 | `sshd` 没启动 |
| `timed out` | 端口在监听但不回应 | Termux 被冻结（或 sshd 卡住） |
| `认证失败` / `Permission denied` | sshd 正常，密码或用户名不对 | 两边密码不一致 / 用户名错 |
| `rish` 报 `Request timeout` | Shizuku 连接断了 | 重启 Shizuku、限制电池优化 |

更多（`libcrypto.so.4`、dex 权限、`down` 文件、`/sdcard` 索引、uid 换算等）见
[docs/troubleshooting.md](docs/troubleshooting.md)。

## 仓库地址

- GitHub：<https://github.com/GrayGhost0827/dsh-android-bridge>
- AtomGit：<https://atomgit.com/GrayGhost/dsh-android-bridge>

## License

MIT
