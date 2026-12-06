#!/usr/bin/env bash
#
# run-dup-check.sh — 重复代码扫描（jscpd 精确克隆）+ 口径统计
#
# 为什么钉版本：jscpd 的重复率对参数极敏感（min-tokens 30→100 时 4.90%→0.83%），
# 工具版本与参数必须锁死，数字才可跨提交比较。本脚本是**唯一**允许写这些参数的地方。
#
# 为什么不用 package.json：仓库没有 Node 工程，jscpd 通过 npx 临时拉取（缓存在
# ~/.npm），不进仓库、不加依赖文件，也不安装全局包。
#
# 统计口径（scripts/dup-gate.py）：macOS↔iOS 对称视图 = 一对 clone 里恰好一侧在
# TingFi/Mac/ 下 → 计为「平台双胞胎」排除；同文件 / 普通跨文件照常计入。
#
# 用法：
#   scripts/run-dup-check.sh --report-only   # 只报告（永远 exit 0），CI 用
#   scripts/run-dup-check.sh --enforce       # 与 scripts/dup-baseline.json 比，超了 exit 1
#   scripts/run-dup-check.sh                 # 默认 --report-only
#
# 环境变量：
#   DUP_GATE_OUT    jscpd 报告输出目录（默认 mktemp -d /tmp/tingfi-dup-XXXXXX）
#
# 退出码：透传 dup-gate.py；jscpd 本身跑不起来 = 1（扫不出来就不给数字，
#         不把「工具故障」伪装成「0 重复」；CI 的 report-only job 用 continue-on-error 兜住）。

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JSCPD_VERSION="5.4.3"
OUT="${DUP_GATE_OUT:-$(mktemp -d "${TMPDIR:-/tmp}/tingfi-dup-XXXXXX")}"
REPORT="$OUT/jscpd-report.json"

if [ $# -eq 0 ]; then
  set -- --report-only
fi

command -v npx >/dev/null 2>&1 || {
  echo "❌ 找不到 npx：跑 jscpd@$JSCPD_VERSION 需要 Node ≥18（不需要 npm install，脚本用 npx 临时拉取）" >&2
  exit 1
}

cd "$ROOT"
mkdir -p "$OUT"
echo "jscpd@$JSCPD_VERSION · 输出目录 $OUT"
if ! npx -y "jscpd@$JSCPD_VERSION" \
    --min-tokens 50 \
    --min-lines 5 \
    --pattern 'TingFi/**/*.swift' \
    --reporters json \
    --output "$OUT" \
    --silent \
    . ; then
  echo "❌ jscpd 运行失败（网络 / npm 缓存 / 版本解析）" >&2
  exit 1
fi

if [ ! -f "$REPORT" ]; then
  echo "❌ jscpd 未产出 $REPORT" >&2
  exit 1
fi

exec python3 "$ROOT/scripts/dup-gate.py" --report "$REPORT" "$@"
