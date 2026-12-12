#!/usr/bin/env bash
#
# quit-running-app-test.sh — scripts/quit-running-app.sh 的脚本级测试
#
# 用法：bash scripts/tests/quit-running-app-test.sh
#
# 安全边界：
#   - 只在本机临时目录里造桩进程，不碰真实 TingFi 安装目录、不碰用户数据；
#   - MAILAI_QUIT_APP_ID 固定成一个不存在的 bundle id，确保 osascript 必然失败、
#     绝不会去退出真实在跑的 TingFi。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$ROOT/scripts/quit-running-app.sh"
FAKE_APP_ID="com.daxmate.qqplayer.macos.quit-script-test"
# 用 pwd -P 规范化路径：脚本里按 bundle 路径匹配进程，ps 显示的是真实路径（/tmp -> /private/tmp）
WORK="$(cd "$(mktemp -d /tmp/tingfi-quit-test.XXXXXX)" && pwd -P)"
BUNDLE="$WORK/TingFi.app"
mkdir -p "$BUNDLE/Contents/MacOS"
TEST_PIDS=""
FAILS=0

cleanup() {
  local p
  for p in $TEST_PIDS; do
    kill -KILL "$p" 2>/dev/null || true
  done
  # 兜底：清掉任何命令行仍指向临时 bundle 的残留桩进程
  pkill -f "$WORK" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

# 等某个匹配串真的出现进程再继续：固定 sleep 在慢机器/高负载下会假失败
wait_for_proc() { # <pattern> <label>
  local i=0
  while [ "$i" -lt 30 ]; do
    if pgrep -f "$1" >/dev/null 2>&1; then return 0; fi
    sleep 0.1
    i=$((i + 1))
  done
  echo "❌ 桩进程未在 3s 内就绪：$2（匹配 $1）" >&2
  return 1
}

pass() { echo "✅ $1"; }
fail() { echo "❌ $1"; FAILS=$((FAILS + 1)); }

# pid 是否仍存活（僵尸视为已退出）
alive() {
  local st
  st="$(ps -o stat= -p "$1" 2>/dev/null | tr -d ' ' || true)"
  [ -n "$st" ] && [ "${st#Z}" = "$st" ]
}

assert_dead() {
  if alive "$1"; then fail "$2（pid $1 仍存活）"; else pass "$2"; fi
}

assert_alive() {
  if alive "$1"; then pass "$2"; else fail "$2（pid $1 意外消失）"; fi
}

# 调用被测脚本；match 传空串表示用生产默认（按 bundle 路径匹配）
run_quit() { # <match> <timeout> <bundle>
  MAILAI_QUIT_MATCH="$1" MAILAI_QUIT_TIMEOUT="$2" MAILAI_QUIT_APP_ID="$FAKE_APP_ID" \
    bash "$SCRIPT" "$3" 2>&1
}

echo "工作目录：$WORK"
echo

echo "── case 1：正常退出（目标进程消失、退出码 0）"
if pgrep -f 'sleep 60' >/dev/null 2>&1; then
  fail "case 1 前置：机器上已有 sleep 60 进程，为避免误杀先跳过"
else
  sleep 60 &
  pid=$!
  TEST_PIDS="$TEST_PIDS $pid"
  rc=0
  out="$(run_quit 'sleep 60' 1 "$BUNDLE")" || rc=$?
  echo "$out" | sed 's/^/   | /'
  [ "$rc" -eq 0 ] && pass "case 1 退出码 0" || fail "case 1 退出码 $rc（期望 0）"
  assert_dead "$pid" "case 1 目标进程已退出"
fi

echo
echo "── case 2：没在运行（退出码 0、提示未在运行）"
rc=0
out="$(run_quit 'tingfi-quit-test-no-such-process' 1 "$BUNDLE")" || rc=$?
echo "$out" | sed 's/^/   | /'
[ "$rc" -eq 0 ] && pass "case 2 退出码 0" || fail "case 2 退出码 $rc（期望 0）"
case "$out" in
  *未在运行*) pass "case 2 输出含「未在运行」" ;;
  *) fail "case 2 输出缺少「未在运行」" ;;
esac

echo
echo "── case 3：不误杀无关进程"
sleep 61 &
bystander=$!
TEST_PIDS="$TEST_PIDS $bystander"
rc=0
out="$(run_quit 'sleep 60' 1 "$BUNDLE")" || rc=$?
echo "$out" | sed 's/^/   | /'
[ "$rc" -eq 0 ] && pass "case 3 退出码 0" || fail "case 3 退出码 $rc（期望 0）"
assert_alive "$bystander" "case 3 无关进程 sleep 61 未被误杀"

echo
echo "── case 4：超时升级（忽略 TERM → SIGKILL 并告警）"
bash -c 'trap "" TERM; while :; do sleep 0.2; done' tingfi-quit-test-stubborn &
stubborn=$!
TEST_PIDS="$TEST_PIDS $stubborn"
wait_for_proc "tingfi-quit-test-stubborn" "case 4 桩进程"
rc=0
out="$(run_quit 'tingfi-quit-test-stubborn' 0 "$BUNDLE")" || rc=$?
echo "$out" | sed 's/^/   | /'
[ "$rc" -eq 0 ] && pass "case 4 退出码 0（强制退出后）" || fail "case 4 退出码 $rc（期望 0）"
case "$out" in
  *SIGKILL*) pass "case 4 走到 SIGKILL 分支并打印警告" ;;
  *) fail "case 4 输出缺少 SIGKILL 警告" ;;
esac
assert_dead "$stubborn" "case 4 忽略 TERM 的进程最终被杀死"

echo
echo "── case 5：默认匹配串按 bundle 路径生效（不设 MAILAI_QUIT_MATCH）"
# 桩进程用循环而不是 exec sleep：被 TERM 后不会留下孤儿 sleep
printf '#!/bin/bash\nwhile :; do sleep 0.2; done\n' > "$BUNDLE/Contents/MacOS/TingFi"
chmod +x "$BUNDLE/Contents/MacOS/TingFi"
"$BUNDLE/Contents/MacOS/TingFi" &
fakeapp=$!
TEST_PIDS="$TEST_PIDS $fakeapp"
wait_for_proc "$BUNDLE/Contents/MacOS/" "case 5 桩进程"
rc=0
out="$(run_quit '' 1 "$BUNDLE")" || rc=$?
echo "$out" | sed 's/^/   | /'
[ "$rc" -eq 0 ] && pass "case 5 退出码 0" || fail "case 5 退出码 $rc（期望 0）"
case "$out" in
  *"有 1 个进程正在运行"*) pass "case 5 默认匹配串找到了 bundle 内进程" ;;
  *) fail "case 5 默认匹配串未定位到 bundle 内进程" ;;
esac
assert_dead "$fakeapp" "case 5 bundle 内桩进程已退出"

echo
echo "── case 6：异常 locale 下不得出现 unbound variable（C locale / 非 UTF-8）"
# 回归：曾出现 `MATCH?: unbound variable`（多字节全角标点紧贴 $VAR 时被某些 shell 吞进变量名）
rc=0
out="$(LC_ALL=C LANG=C run_quit "tingfi-quit-test-no-such-process" 0 "$BUNDLE")" || rc=$?
echo "$out" | sed 's/^/   | /'
[ "$rc" -eq 0 ] && pass "case 6 C locale 退出码 0" || fail "case 6 C locale 退出码 $rc（期望 0）"
case "$out" in
  *"unbound variable"*) fail "case 6 C locale 下仍报 unbound variable" ;;
  *"未在运行"*) pass "case 6 C locale 下正常输出" ;;
  *) fail "case 6 C locale 输出异常" ;;
esac

echo
echo "── case 7：通过 sh 调用同样不得报错"
rc=0
out="$(LC_ALL=C MAILAI_QUIT_MATCH="tingfi-quit-test-no-such-process" sh "$SCRIPT" "$BUNDLE" 2>&1)" || rc=$?
echo "$out" | sed 's/^/   | /'
[ "$rc" -eq 0 ] && pass "case 7 sh 调用退出码 0" || fail "case 7 sh 调用退出码 $rc（期望 0）"
case "$out" in
  *"unbound variable"*) fail "case 7 sh 下仍报 unbound variable" ;;
  *"未在运行"*) pass "case 7 sh 下正常输出" ;;
  *) fail "case 7 sh 输出异常" ;;
esac

echo
if [ "$FAILS" -eq 0 ]; then
  echo "✅ 全部通过"
  exit 0
fi
echo "❌ 失败 $FAILS 项"
exit 1
