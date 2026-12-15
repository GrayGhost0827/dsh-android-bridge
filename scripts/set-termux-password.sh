#!/usr/bin/env bash
# 通过已可用的 SSH（termux-ssh）重新设置 Termux 的登录密码，并同步 password 文件。
#
# 为什么能非交互：termux-auth 的 passwd 只要求输入两次新密码，不校验旧密码，
# 并且从 stdin 读输入，所以可以用管道喂给它，不用键盘注入。
#
# 用法：
#   bash scripts/set-termux-password.sh            # 自动生成 20 位随机密码
#   bash scripts/set-termux-password.sh 'MyPass2026'
set -euo pipefail

TOOLS=${BRIDGE_HOME:-$HOME}/tools/termux-ssh
NEW=${1:-}

case "$NEW" in
  *[!A-Za-z0-9_-]*)
    echo "密码只允许字母、数字、_ 和 -（避免 shell 引用和 sshd 配置的麻烦）" >&2
    exit 2
    ;;
esac

if [ -z "$NEW" ]; then
  NEW=$(node -e 'console.log(require("crypto").randomBytes(15).toString("base64url"))')
fi
[ ${#NEW} -ge 8 ] || { echo "密码至少 8 位" >&2; exit 2; }

OUT=$(termux-ssh "printf '%s\\n%s\\n' '$NEW' '$NEW' | passwd" 2>&1 || true)
printf '%s\n' "$OUT"
printf '%s' "$OUT" | grep -q 'successfully set' || { echo "设置失败 —— 上面的输出是 Termux 的答复" >&2; exit 1; }

printf '%s' "$NEW" > "$TOOLS/password"
chmod 600 "$TOOLS/password"

termux-ssh 'echo AUTH-OK' >/dev/null || { echo "写入了文件但新密码验证失败" >&2; exit 1; }
echo "✓ 已更新，新密码：$NEW"
echo "  （也写进了 $TOOLS/password，权限 600；不需要记）"
