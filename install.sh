#!/usr/bin/env bash
# dsh-android-bridge —— 把 DSH（DeepSeek Harness）接到本机的 Shizuku 和 Termux。
#
# 安装内容：
#   1. rish（Shizuku 远程 shell，uid 2000）—— 从本机已装的 Shizuku APK 提取，不随仓库分发
#   2. termux-ssh（Node ssh2 客户端，连用户自己的 Termux）
#   3. 两个包装器放进 $PREFIX/bin
#   4. 每台设备独立的随机密码（写进 ~/tools/termux-ssh/password，权限 600）
#   5. 探测 Termux 的 uid 并写入 ~/tools/termux-ssh/user
#
# 幂等：重复运行只补缺的东西，不覆盖已有密码。
#
# 用法：
#   bash install.sh
#   SHIZUKU_APK=/path/to/shizuku-base.apk bash install.sh   # 自动找不到 APK 时手动指定
#   BRIDGE_HOME=/tmp/test bash install.sh                  # 装到别处试跑
set -euo pipefail

REPO=$(cd "$(dirname "$0")" && pwd)
PREFIX_DIR=${PREFIX:-/data/data/com.dsharnessmobile.shell/files/usr}
HOME_DIR=${BRIDGE_HOME:-$HOME}
PKG=${DSH_PACKAGE:-$(basename "$(dirname "$(dirname "$PREFIX_DIR")")")}
TOOLS="$HOME_DIR/tools/termux-ssh"
BIN="$PREFIX_DIR/bin"
SHIZUKU_PKG="moe.shizuku.privileged.api"
SHIZUKU_APK=${SHIZUKU_APK:-}
TERMUX_PKG="com.termux"

say()  { printf '\n\033[1m== %s\033[0m\n' "$*"; }
ok()   { printf '   \033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '   \033[33m!\033[0m %s\n' "$*"; }
die()  { printf '   \033[31m✗\033[0m %s\n' "$*" >&2; exit 1; }

[ -d "$REPO/tools/termux-ssh" ] || die "仓库不完整：缺 tools/termux-ssh"
command -v node >/dev/null 2>&1 || die "找不到 node（DSH 自带环境里应该有）"

# ---------------------------------------------------------------- 1. rish
say "1/5 安装 rish（Shizuku 远程 shell）"
SK="$HOME_DIR/.shizuku"
mkdir -p "$SK"

if [ -s "$SK/rish" ] && [ -s "$SK/rish_shizuku.dex" ]; then
  ok "rish 文件已存在，保留"
else
  # 找 Shizuku APK：显式指定 > 已可用 rish 反查 > 失败提示
  if [ -z "$SHIZUKU_APK" ] && [ -x "$BIN/rish" ]; then
    SHIZUKU_APK=$("$BIN/rish" -c "pm path $SHIZUKU_PKG" 2>/dev/null | head -1 | sed 's/^package://')
  fi
  if [ -z "$SHIZUKU_APK" ] || [ ! -r "$SHIZUKU_APK" ]; then
    die "找不到 Shizuku 的 APK。请把路径传进来：
       SHIZUKU_APK=/data/app/.../moe.shizuku.privileged.api-.../base.apk bash install.sh
     （路径可用 Shizuku 授权后的命令 pm path $SHIZUKU_PKG 取得）"
  fi
  command -v unzip >/dev/null 2>&1 || die "需要 unzip 来从 APK 提取 rish"
  unzip -p "$SHIZUKU_APK" assets/rish > "$SK/rish" || die "APK 里没有 assets/rish"
  unzip -p "$SHIZUKU_APK" assets/rish_shizuku.dex > "$SK/rish_shizuku.dex" || die "APK 里没有 assets/rish_shizuku.dex"
  # rish 脚本里的 RISH_APPLICATION_ID 默认值是占位符 PKG，必须换成调用方包名
  sed -i "s/=\"PKG\"/=\"$PKG\"/" "$SK/rish"
  ok "从 APK 提取并绑定到 $PKG"
fi
chmod 700 "$SK/rish"
chmod 400 "$SK/rish_shizuku.dex"   # Android 14+（SDK 34+）拒绝加载可写 dex
ok "$SK"

# ------------------------------------------------------------ 2. wrappers
say "2/5 安装包装器到 $BIN"
mkdir -p "$BIN"
cat > "$BIN/rish" <<EOF
#!$PREFIX_DIR/bin/bash
# 通过 Shizuku 以 shell(uid 2000) 身份执行命令：rish -c 'id -u'
exec "$SK/rish" "\$@"
EOF
cat > "$BIN/termux-ssh" <<EOF
#!$PREFIX_DIR/bin/bash
# 在用户自己的 Termux 里执行命令：termux-ssh 'id -u'
if [ -r "$TOOLS/password" ]; then
  TERMUX_SSH_PASSWORD="\$(cat "$TOOLS/password")"
  export TERMUX_SSH_PASSWORD
fi
exec "$PREFIX_DIR/bin/node" "$TOOLS/termux-ssh.mjs" "\$@"
EOF
chmod 755 "$BIN/rish" "$BIN/termux-ssh"
ok "rish, termux-ssh 已在 PATH 中"

say "3/5 安装 termux-ssh（含 ssh2 依赖）"
mkdir -p "$TOOLS"
cp -f "$REPO/tools/termux-ssh/termux-ssh.mjs" "$REPO/tools/termux-ssh/package.json" "$REPO/tools/termux-ssh/package-lock.json" "$TOOLS/"
if [ ! -d "$TOOLS/node_modules/ssh2" ]; then
  if command -v npm >/dev/null 2>&1; then
    (cd "$TOOLS" && npm install --omit=dev --no-audit --no-fund >/dev/null 2>&1) || \
      warn "npm install 失败（离线？）—— 联网后在 $TOOLS 里手动跑一次 npm install"
  else
    warn "找不到 npm，无法安装 ssh2 依赖；请手动在 $TOOLS 里跑 npm install"
  fi
fi
chmod 700 "$TOOLS"
ok "$TOOLS"

say "4/5 生成本机凭据（每台设备独立）"
if [ -s "$TOOLS/password" ]; then
  ok "已有密码文件，保留不动"
else
  PW=$(node -e 'console.log(require("crypto").randomBytes(15).toString("base64url"))')
  [ ${#PW} -ge 16 ] || die "密码生成失败"
  printf '%s' "$PW" > "$TOOLS/password"
  chmod 600 "$TOOLS/password"
  ok "新密码已生成（写在 $TOOLS/password）"
fi

say "5/5 探测 Termux 身份并写配置"
UID_NUM=""
if command -v rish >/dev/null 2>&1 && timeout 30 rish -c 'id -u' >/dev/null 2>&1; then
  ok "rish 正常（Shizuku shell 可用）"
  UID_NUM=$(rish -c "dumpsys package $TERMUX_PKG 2>/dev/null | grep -m1 -oE 'userId=[0-9]+'" 2>/dev/null | cut -d= -f2 || true)
  [ -n "$UID_NUM" ] || UID_NUM=$(rish -c "pm list packages -U 2>/dev/null | grep \"package:$TERMUX_PKG \" | grep -oE 'uid:[0-9]+' | cut -d: -f2" 2>/dev/null || true)
else
  warn "rish 不可用：Shizuku 没启动，或本应用没在 Shizuku 里授权"
fi

if [ -n "$UID_NUM" ] && [ "$UID_NUM" -ge 10000 ] 2>/dev/null; then
  printf 'u0_a%d' "$((UID_NUM - 10000))" > "$TOOLS/user"
  chmod 600 "$TOOLS/user"
  ok "Termux = $(cat "$TOOLS/user") (uid $UID_NUM)"
else
  warn "没探测到 $TERMUX_PKG 的 uid（Termux 没装，或 rish 不通）"
  [ -s "$TOOLS/user" ] || warn "$TOOLS/user 还是空的，termux-ssh 的 SSH 阶段会报缺用户名"
fi

say "完成"
cat <<EOF
  接下来（Termux 侧的第一次配置需要你手动做一次）：
     1. 打开 Termux，运行：passwd          # 设成这个密码：
        $(cat "$TOOLS/password" 2>/dev/null || echo '(见 ~/tools/termux-ssh/password)')
     2. 运行：sshd
     3. 想让 sshd 以后随 Termux 自动起：
          pkg install -y termux-services
          rm -f \$PREFIX/var/service/sshd/down
          # 重开 Termux 后会被 runsvdir 自动拉起
     4. 回到 DSH：bash "$REPO/doctor.sh"
  再把规则并进全局说明（已有内容请手动合并）：
     cat "$REPO/share/AGENTS.section.md" >> ~/.dsh/AGENTS.md
EOF
