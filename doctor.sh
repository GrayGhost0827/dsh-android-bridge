#!/usr/bin/env bash
# 自检：三条执行通道、凭据文件、shizuku 的 dex 权限、Termux 的 sshd 服务状态。
# 只做读操作和连通性探测，不修改任何东西。
# 退出码 = 失败的检查项数量（0 表示全部通过）。
set -uo pipefail

HOME_DIR=${BRIDGE_HOME:-$HOME}
TOOLS="$HOME_DIR/tools/termux-ssh"
FAIL=0

ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
bad()  { printf '  \033[31m✗\033[0m %s\n' "$*"; FAIL=$((FAIL + 1)); }
warn() { printf '  \033[33m!\033[0m %s\n' "$*"; }

echo "== 1. bash（DSH 自带环境）"
printf '  uid=%s home=%s\n' "$(id -u)" "$HOME"
if [ -w "$HOME" ]; then ok "可写"; else bad "HOME 不可写"; fi

echo
echo "== 2. rish（Shizuku，uid 2000）"
if [ -x "$HOME_DIR/.shizuku/rish" ]; then ok "rish 脚本存在"; else bad "缺 ~/.shizuku/rish（跑 install.sh）"; fi
for f in "$HOME_DIR/.shizuku/rish" "$HOME_DIR/.shizuku/rish_shizuku.dex"; do
  [ -e "$f" ] || continue
  perm=$(stat -c '%a' "$f" 2>/dev/null || stat -f '%Lp' "$f")
  printf '  %s 权限 %s\n' "$(basename "$f")" "$perm"
done
if [ -e "$HOME_DIR/.shizuku/rish_shizuku.dex" ]; then
  case "$(stat -c '%a' "$HOME_DIR/.shizuku/rish_shizuku.dex" 2>/dev/null || echo x)" in
    *[2367]) warn "dex 可写 —— Android 14+ 会拒绝加载（chmod 400）";;
  esac
fi
if timeout 30 rish -c 'id -u' >/dev/null 2>&1; then
  ok "rish 可用（uid $(timeout 30 rish -c 'id -u' 2>/dev/null)）"
else
  bad "rish 不通 → 多半是 Shizuku 连接被系统掐了：重启 Shizuku 服务，或把本应用和 Shizuku 都设为「不限制电池」"
  warn "（如果 rish 文件都没装，先跑 install.sh）"
fi

echo
echo "== 3. termux-ssh（用户自己的 Termux）"
[ -s "$TOOLS/user" ]    && ok "user 文件: $(cat "$TOOLS/user")" || bad "缺 ~/tools/termux-ssh/user（install.sh 探测 Termux uid）"
[ -s "$TOOLS/password" ] && ok "password 文件存在（600）" || bad "缺 ~/tools/termux-ssh/password"
[ -d "$TOOLS/node_modules/ssh2" ] && ok "ssh2 依赖已装" || bad "缺 node_modules/ssh2（在 $TOOLS 里 npm install）"
OUT=$(timeout 30 termux-ssh 'echo __ok__' 2>&1); rc=$?
if [ "$rc" = 0 ] && printf '%s' "$OUT" | grep -q __ok__; then
  ok "termux-ssh 连接成功（uid $(timeout 30 termux-ssh 'id -u' 2>/dev/null)）"
elif printf '%s' "$OUT" | grep -q '22.*拒绝连接\|ECONNREFUSED'; then
  bad "Termux 的 sshd 没在跑 → 打开 Termux 执行 sshd（或装 termux-services 让它自起）"
elif printf '%s' "$OUT" | grep -q '认证失败\|authentication'; then
  bad "SSH 认证失败 → Termux 里的密码与 password 文件不一致（见 scripts/set-termux-password.sh）"
elif printf '%s' "$OUT" | grep -q '超时\|timeout'; then
  bad "连接超时 → Termux 可能被系统冻结：在 Termux 里跑 termux-wake-lock，或关闭 Termux 的电池优化"
else
  bad "termux-ssh 失败（rc=$rc）: $(printf '%s' "$OUT" | tail -1)"
fi

echo
echo "== 4. Termux 里的 sshd 是否由 termux-services 托管（可选）"
if timeout 30 termux-ssh 'export SVDIR=$PREFIX/var/service; ls $SVDIR/sshd 2>/dev/null' >/dev/null 2>&1; then
  if timeout 30 termux-ssh '[ -f $PREFIX/var/service/sshd/down ]' 2>/dev/null; then
    warn "已装 termux-services 但 sshd 还带 down 标志 → rm -f \$PREFIX/var/service/sshd/down"
  else
    ok "sshd 服务已 enabled（sv status: $(timeout 30 termux-ssh 'export SVDIR=$PREFIX/var/service; sv status sshd 2>&1 | head -1' 2>/dev/null | cut -c1-60)）"
  fi
else
  warn "未检测到 termux-services / sshd 服务定义（SSH 不通时这项无法判断）"
fi

echo
if [ "$FAIL" = 0 ]; then
  echo "全部通过。"
else
  echo "有 $FAIL 项未通过 —— 对照上面每条的提示处理。"
fi
exit "$FAIL"
