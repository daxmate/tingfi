#!/usr/bin/env bash
#
# quit-running-app.sh — 退出正在运行的 TingFi 实例（覆盖安装前调用）
#
# 为什么需要：build-app.sh --install 会把旧 bundle 移到 /tmp 再 ditto 覆盖，但正在跑的
# 旧进程仍然持有内存里的旧二进制，open 只会把旧窗口激活 —— 用户以为装了新版，实际跑的
# 还是旧代码；更糟的是磁盘上的 bundle 已被替换，活着的进程与磁盘上的二进制对不上
# （pid / 二进制时间排查时令人误解）。
#
# 用法：
#   scripts/quit-running-app.sh <bundle-path>
#
# 退出码：
#   0  该 bundle 下已无存活进程（可能本来就没在跑）
#   1  多次尝试后仍有进程存活
#   2  用法/参数错误
#
# 环境变量（仅供测试覆盖，生产用默认值）：
#   MAILAI_QUIT_MATCH     进程匹配串（默认 "<bundle-path>/Contents/MacOS/"）
#   MAILAI_QUIT_TIMEOUT   优雅退出轮询超时秒数（默认 8）
#   MAILAI_QUIT_APP_ID    AppleScript 退出用的 bundle id（默认 com.daxmate.qqplayer.macos）
#
# 隐私：只打印进程数量与路径，不打印命令行（命令行可能含账户等参数）。
set -euo pipefail

BUNDLE="${1:-}"
if [ -z "$BUNDLE" ] || [ "$BUNDLE" = "/" ]; then
  echo "用法: $0 <bundle-path>" >&2
  exit 2
fi
if [ "$#" -gt 1 ]; then
  echo "用法: $0 <bundle-path>" >&2
  exit 2
fi

MATCH="${MAILAI_QUIT_MATCH:-$BUNDLE/Contents/MacOS/}"
TIMEOUT="${MAILAI_QUIT_TIMEOUT:-8}"
APP_ID="${MAILAI_QUIT_APP_ID:-com.daxmate.qqplayer.macos}"

case "$TIMEOUT" in
  ''|*[!0-9]*)
    echo "❌ MAILAI_QUIT_TIMEOUT 必须是非负整数：${TIMEOUT}" >&2
    exit 2
    ;;
esac

# 本脚本自身的命令行只含 bundle 路径、不含 "/Contents/MacOS/"，因此不会自匹配。
# 僵尸进程（stat 以 Z 开头）已无实际执行权，等待父进程回收即可，不能算「仍在运行」，
# 否则 SIGKILL 之后会误报「仍有进程存活」。
find_pids() {
  local p st out=""
  for p in $(pgrep -f "$MATCH" 2>/dev/null || true); do
    st="$(ps -o stat= -p "$p" 2>/dev/null | tr -d " ")"
    case "$st" in
      ""|Z*) continue ;;
    esac
    out="$out $p"
  done
  printf '%s' "${out# }"
}

# 只打印 pid，不打印命令行
describe_pids() {
  local p
  for p in $1; do
    echo "   pid $p"
  done
}

wait_gone() { # <seconds>
  local deadline
  deadline=$(( $(date +%s) + $1 ))
  while :; do
    if [ -z "$(find_pids)" ]; then
      return 0
    fi
    [ "$(date +%s)" -ge "$deadline" ] && return 1
    sleep 0.2
  done
}

pids="$(find_pids)"
if [ -z "$pids" ]; then
  echo "ℹ️  TingFi 未在运行（匹配：${MATCH}）"
  exit 0
fi

count="$(printf '%s\n' "$pids" | wc -l | tr -d ' ')"
echo "▶︎ 有 ${count} 个进程正在运行（匹配：${MATCH}），先请求退出"

# 1) 优雅：让 App 自己走退出流程（会落盘窗口状态等）
osascript -e "tell application id \"$APP_ID\" to quit" >/dev/null 2>&1 || true

if wait_gone "$TIMEOUT"; then
  echo "✅ 已优雅退出（${TIMEOUT}s 内）"
  exit 0
fi

# 2) 升级：SIGTERM
echo "⚠️  ${TIMEOUT}s 内未退出，发送 SIGTERM"
# shellcheck disable=SC2086  # pids 是空格/换行分隔的 pid 列表，需要分词
kill -TERM $pids 2>/dev/null || true
if wait_gone 3; then
  echo "✅ 已在 SIGTERM 后退出"
  exit 0
fi

# 3) 最后手段：SIGKILL
echo "⚠️  SIGTERM 后仍未退出，发送 SIGKILL（最后手段：进程不走正常退出流程，可能有未落盘的状态，请检查）"
# shellcheck disable=SC2086  # 同上
kill -KILL $pids 2>/dev/null || true
wait_gone 2 || true

pids="$(find_pids)"
if [ -z "$pids" ]; then
  echo "✅ 已强制退出（SIGKILL）"
  exit 0
fi

echo "❌ 仍有进程存活：" >&2
describe_pids "$pids" >&2
exit 1
