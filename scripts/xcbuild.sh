#!/usr/bin/env bash
#
# xcbuild.sh — TingFi（原 QQPlayer）统一构建入口（共享 SPM 缓存 + 独立 DerivedData）
#
# 为什么存在：
#   Xcode 每次在新 DerivedData 路径下构建，都会新建一个空的 SourcePackages 并重新
#   解析/clone 全部 SPM 依赖（GRDB.swift 的 git 子模块 SQLiteLib 在慢网络下能挂 1-2
#   小时）。本项目早就有一份完整缓存，但靠人手写 `-clonedSourcePackagesDirPath`
#   很容易漏 —— 本脚本把它固化成唯一入口，所有 worktree / 子代理一律走这里。
#
# 用法（与 xcodebuild 参数完全一致，脚本自动补两个路径参数）：
#   scripts/xcbuild.sh build-for-testing -scheme TingFi -destination 'generic/platform=iOS Simulator'
#   scripts/xcbuild.sh build -scheme TingFiMac -destination 'platform=macOS'
#   scripts/xcbuild.sh test -scheme TingFi -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
#
# 环境变量：
#   QQPLAYER_DD       覆盖 DerivedData 路径（默认 <工作树根>/build/DerivedData，按工作区隔离防互踩）
#   QQPLAYER_SPM      显式指定共享 SPM 缓存路径；指定后严格校验，不合格直接失败、不回退
#                     （不设时按候选链自动解析：本工作树 → 主仓库 → 兄弟 worktree → Xcode 默认 DerivedData）
#   QQPLAYER_BUILD_DIR 覆盖统一产物根目录（默认 <工作树根>/build）
#   QQPLAYER_NO_LOCK  置 1 跳过构建锁（仅在确知无并发构建时用）
#
# 构建锁（2026-09-13 立，血的教训）：
#   两个 worktree 同时构建时，SPM 会对**同一份共享 clone 缓存**做并发解析——
#   实测会把 repositories/<pkg> 镜像清空并重新 `git clone --mirror`（日志特征
#   `skipping cache due to an error: ... already exists unexpectedly`），慢网络下
#   克隆挂死、构建 CPU 归零、缓存处于半残状态（当日两次踩坑，含子代理构建）。
#   DerivedData 会话名隔离挡不住这个（踩的是共享 clone 缓存）→ 这里用目录锁把**所有**
#   走本入口的构建全局串行化；后到者排队等待，超时/陈旧锁自动清理。
#
# 退出码：0 成功｜2 共享 SPM 缓存不合格或缺失｜3 构建锁等待超时｜4 成品复制失败
set -euo pipefail

PROGRESS_PID=""
SHOW_PROGRESS=0
if [ -t 1 ]; then
  SHOW_PROGRESS=1
fi

stop_progress() {
  if [ -n "${PROGRESS_PID}" ]; then
    pkill -P "${PROGRESS_PID}" 2>/dev/null || true
    kill "${PROGRESS_PID}" 2>/dev/null || true
    wait "${PROGRESS_PID}" 2>/dev/null || true
    PROGRESS_PID=""
    printf '\r\033[K'
  fi
}

# 进度口径（分母是「计划编译单元数」，不是本次实际任务数）：
# - 已完成：原始日志里逐文件编译行数——SwiftCompile <variant> <arch> /path（排除
#   "Compiling\ ..." 批量行与 "(in target ...)" 汇总行）＋ CompileC 行。
# - 总数：xcodebuild 生成的构建计划 manifest.json（Xcode 私有格式，commands 里
#   swift-driver-compilation 的 .swift inputs 数 + ccompile 条数 + tool=shell 且
#   description 以 "CompileC " 开头的 C++/ObjC++ 编译条数）。
#   增量构建时 manifest 仍是全项目计划，分母可能偏大。
#   manifest 找不到/解析失败时降级为阶段文字，不影响构建。
manifest_total() {
  /usr/bin/python3 - "${DERIVED_DATA}" "${STARTED_AT}" <<'PY' 2>/dev/null
import json, os, sys
root, start = sys.argv[1], int(sys.argv[2])
xcb = os.path.join(root, "Build", "Intermediates.noindex", "XCBuildData")
best, best_m = None, -1.0
try:
    names = os.listdir(xcb)
except OSError:
    sys.exit(0)
for name in names:
    if not name.endswith(".xcbuilddata"):
        continue
    p = os.path.join(xcb, name, "manifest.json")
    try:
        st = os.stat(p)
    except OSError:
        continue
    if int(st.st_mtime) < start:
        continue
    if st.st_mtime >= best_m:
        best, best_m = p, st.st_mtime
if best is None:
    sys.exit(0)
try:
    with open(best, "r", encoding="utf-8") as f:
        data = json.load(f)
    total = 0
    for cmd in data.get("commands", {}).values():
        tool = cmd.get("tool")
        desc = cmd.get("description") or ""
        if tool == "swift-driver-compilation":
            total += sum(1 for i in (cmd.get("inputs") or []) if str(i).endswith(".swift"))
        elif tool == "ccompile" or (tool == "shell" and str(desc).startswith("CompileC ")):
            total += 1
    if total > 0:
        print(total)
except Exception:
    sys.exit(0)
PY
}

start_progress() {
  if [ "${SHOW_PROGRESS}" -ne 1 ]; then
    return 0
  fi
  (
    TOTAL=""
    while true; do
      elapsed=$(( $(date +%s) - STARTED_AT ))
      count="$(grep -cE '^(SwiftCompile [^ ]+ [^ ]+ /|CompileC )' "${LOG}" 2>/dev/null)" || count=0
      if [ -z "${TOTAL}" ]; then
        TOTAL="$(manifest_total)" || TOTAL=""
      fi
      if [ "${count}" -eq 0 ]; then
        printf '\r\033[K⏳ 构建中… %ss｜准备构建…（解析依赖/生成构建计划）' "${elapsed}"
      elif [ -z "${TOTAL}" ]; then
        printf '\r\033[K⏳ 构建中… %ss｜已完成 %s 个编译任务' "${elapsed}" "${count}"
      elif [ "${count}" -ge "${TOTAL}" ]; then
        printf '\r\033[K⏳ 构建中… %ss｜收尾（链接/签名）…' "${elapsed}"
      else
        filled=$(( count * 20 / TOTAL ))
        bar=""
        i=0
        while [ "${i}" -lt 20 ]; do
          if [ "${i}" -lt "${filled}" ]; then
            bar="${bar}█"
          else
            bar="${bar}░"
          fi
          i=$((i + 1))
        done
        pct=$(( count * 100 / TOTAL ))
        printf '\r\033[K⏳ 构建中… %ss｜编译 %s %s/%s (%s%%)' "${elapsed}" "${bar}" "${count}" "${TOTAL}" "${pct}"
      fi
      sleep 2
    done
  ) 2>/dev/null &
  PROGRESS_PID=$!
}

# TTY 下把过滤后的每行先清掉进度行再输出，避免摘要与进度糊在同一行。
emit_lines() {
  while IFS= read -r line || [ -n "${line}" ]; do
    printf '\r\033[K%s\n' "${line}"
  done
}

# 工作树根：每个 worktree 各自一份 build/（产物不再落到 /tmp）。
if command -v git >/dev/null 2>&1; then
  ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
  WORKSPACE_NAME="$(basename "$ROOT")"
  GIT_COMMON_DIR="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
else
  ROOT="$(pwd)"
  WORKSPACE_NAME="$(basename "$ROOT")"
  GIT_COMMON_DIR=""
fi

# 共享 SPM 缓存：本工作树 build/SourcePackagesShared 存在就用；否则回退到主仓库
# （git-common-dir 的父目录），所有 worktree 复用同一份 clone 缓存，不重新 clone。
if [ -n "$GIT_COMMON_DIR" ]; then
  MAIN_ROOT="$(dirname "$GIT_COMMON_DIR")"
else
  MAIN_ROOT="$ROOT"
fi
# ---- 共享 SPM 缓存解析（候选链 + 回退，2026-11-24 加固）----
# 为什么不再只认一个默认路径：不同机器铺缓存的位置不同（本 worktree / 主仓库 /
# 兄弟 worktree / Xcode 默认 DerivedData），而且「目录存在」不等于「缓存完整」——
# 一次中断的构建会留下空壳 SourcePackagesShared，被选中后必然 exit 2，哪怕别处
# 有完整缓存。故改为候选链逐个校验：先到先得，全不合格才报错并列出各自原因。

# 合格判据与 xcodebuild 的报错文案保持一致：两个包的实际 checkout 都在。
spm_cache_ok() {
  [ -d "${1}/checkouts/GRDB.swift" ] && [ -d "${1}/checkouts/SFBAudioEngine" ]
}

# 不合格原因（只用于日志，不参与判断）。
spm_cache_reason() {
  if [ ! -d "${1}" ]; then
    printf '目录不存在'
  elif [ ! -d "${1}/checkouts" ]; then
    printf '缺少 checkouts/（空壳目录）'
  elif [ ! -d "${1}/checkouts/GRDB.swift" ]; then
    printf '缺少 checkouts/GRDB.swift'
  elif [ ! -d "${1}/checkouts/SFBAudioEngine" ]; then
    printf '缺少 checkouts/SFBAudioEngine'
  else
    printf '未知原因'
  fi
}

SHARED_SPM=""
SPM_CANDIDATE_N=0
SPM_TRIED=""

# 试一个候选：同一路径只试一次（本工作树 / 主仓库 / 其它 worktree 常重叠）；
# 合格即采用并返回 0，否则打印跳过原因返回 1。
spm_try_candidate() {
  local cand="${1}"
  case "${SPM_TRIED}" in
    *"|${cand}|"*) return 1 ;;
  esac
  SPM_TRIED="${SPM_TRIED}|${cand}|"
  SPM_CANDIDATE_N=$((SPM_CANDIDATE_N + 1))
  if spm_cache_ok "${cand}"; then
    SHARED_SPM="${cand}"
    echo "✔ 共享 SPM 缓存：${cand}（第 ${SPM_CANDIDATE_N} 候选）"
    return 0
  fi
  echo "✘ 跳过 ${cand}：$(spm_cache_reason "${cand}")" >&2
  return 1
}

# 第 1 候选：QQPLAYER_SPM 显式指定 —— 严格模式，不合格直接失败、不回退。
# （用户点名了某份缓存却被悄悄换掉，比直接报错更难排查。）
if [ -n "${QQPLAYER_SPM:-}" ]; then
  if spm_cache_ok "${QQPLAYER_SPM}"; then
    SHARED_SPM="${QQPLAYER_SPM}"
    echo "✔ 共享 SPM 缓存：${QQPLAYER_SPM}（QQPLAYER_SPM 显式指定）"
  else
    echo "❌ 共享 SPM 缓存不合格：${QQPLAYER_SPM}（$(spm_cache_reason "${QQPLAYER_SPM}")）" >&2
    echo "   QQPLAYER_SPM 是显式指定，脚本不会回退到其它缓存；请修正路径或铺好缓存后重试。" >&2
    exit 2
  fi
fi

# 第 2/3 候选：本工作树 → 主仓库（git-common-dir 的父目录）。
if [ -z "${SHARED_SPM}" ]; then
  for CAND in "${ROOT}/build/SourcePackagesShared" "${MAIN_ROOT}/build/SourcePackagesShared"; do
    if spm_try_candidate "${CAND}"; then break; fi
  done
fi

# 第 4 候选：兄弟 worktree（同一份缓存常被先建好的工作树铺过）。
if [ -z "${SHARED_SPM}" ] && command -v git >/dev/null 2>&1; then
  while IFS= read -r WT_PATH; do
    [ -n "${WT_PATH}" ] || continue
    if spm_try_candidate "${WT_PATH}/build/SourcePackagesShared"; then break; fi
  done <<SPM_WORKTREES
$(git worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p')
SPM_WORKTREES
fi

# 第 5 候选：Xcode 默认 DerivedData（多份合格时取最近修改的那份）。
if [ -z "${SHARED_SPM}" ]; then
  XCODE_SPM_BEST=""
  XCODE_SPM_BEST_MTIME=0
  for CAND in "${HOME}/Library/Developer/Xcode/DerivedData"/*/SourcePackages; do
    if [ ! -d "${CAND}" ]; then continue; fi
    if spm_cache_ok "${CAND}"; then
      CAND_MTIME="$(stat -f %m "${CAND}" 2>/dev/null || echo 0)"
      if [ "${CAND_MTIME}" -gt "${XCODE_SPM_BEST_MTIME}" ]; then
        XCODE_SPM_BEST="${CAND}"
        XCODE_SPM_BEST_MTIME="${CAND_MTIME}"
      fi
    else
      echo "✘ 跳过 ${CAND}：$(spm_cache_reason "${CAND}")" >&2
    fi
  done
  if [ -n "${XCODE_SPM_BEST}" ]; then
    if spm_try_candidate "${XCODE_SPM_BEST}"; then :; fi
  fi
fi

# 全军覆没：列出试过的全部候选 + 给出可执行的下一步，而不是只说「不存在」。
if [ -z "${SHARED_SPM}" ]; then
  echo "❌ 未找到合格的共享 SPM 缓存（已试 ${SPM_CANDIDATE_N} 个候选）" >&2
  echo "   合格判据：checkouts/GRDB.swift 与 checkouts/SFBAudioEngine 同时存在。" >&2
  echo "   已试候选：" >&2
  OLD_IFS="${IFS}"
  IFS='|'
  for TRIED in ${SPM_TRIED}; do
    if [ -n "${TRIED}" ]; then echo "     - ${TRIED}" >&2; fi
  done
  IFS="${OLD_IFS}"
  echo "   下一步：从已构建过的机器 rsync 一份 build/SourcePackagesShared 过来，" >&2
  echo "           或在本机用 Xcode 打开工程解析一次依赖（Package Dependencies → Resolve），" >&2
  echo "           再用 QQPLAYER_SPM=<路径> 显式指定。" >&2
  exit 2
fi

# ---- 共享缓存路径自愈（2026-12-05 事故）----
# 仓库目录改名/迁移后（如 ~/codes/qqplayer-swift → ~/codes/tingfi），共享缓存里的
# workspace-state.json 仍保留旧绝对路径，xcodebuild 会报
#   error: There is no XCFramework found at '<旧根>/artifacts/...'
# 而 artifacts 实体其实就在当前缓存下。改写交给唯一入口脚本（带备份 + 改后校验）；
# 失败只提醒、绝不阻断构建——自愈失败时 xcodebuild 自己会给出真实错误。
if [ -f "${SHARED_SPM}/workspace-state.json" ]; then
  python3 "${ROOT}/scripts/spm-state-heal.py" "${SHARED_SPM}" || \
    echo "⚠️ SPM 缓存路径自愈失败，继续构建" >&2
fi

BUILD_DIR="${QQPLAYER_BUILD_DIR:-$ROOT/build}"
DERIVED_DATA="${QQPLAYER_DD:-$BUILD_DIR/DerivedData}"
mkdir -p "$DERIVED_DATA"

# ---- 构建锁（全局串行；mkdir 原子性做锁，macOS 无 flock）----
LOCK_DIR="/tmp/tingfi-xcbuild.lock"
if [ "${QQPLAYER_NO_LOCK:-0}" != "1" ]; then
  waited=0
  while ! mkdir "$LOCK_DIR" 2>/dev/null; do
    lock_age=0
    if [ -d "$LOCK_DIR" ]; then
      lock_mtime="$(stat -f %m "$LOCK_DIR" 2>/dev/null || echo 0)"
      lock_age=$(( $(date +%s) - lock_mtime ))
    fi
    if [ "$lock_age" -gt 1800 ]; then
      echo "⚠️  构建锁超过 30 分钟未释放（疑似中断残留），强制清理：$LOCK_DIR"
      rmdir "$LOCK_DIR" 2>/dev/null || rm -rf "$LOCK_DIR"
      continue
    fi
    if [ "$waited" -ge 2400 ]; then
      echo "❌ 等待构建锁超时（40 分钟）：${LOCK_DIR}（如确无并发构建，用 QQPLAYER_NO_LOCK=1 绕过）" >&2
      exit 3
    fi
    [ $(( waited % 60 )) -eq 0 ] && echo "⏳ 其他构建进行中，排队等待（已等 ${waited}s）…"
    sleep 5
    waited=$((waited + 5))
  done
  trap 'stop_progress; rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT
  trap 'stop_progress; rmdir "$LOCK_DIR" 2>/dev/null || true; exit 130' INT TERM
else
  trap 'stop_progress' EXIT
  trap 'stop_progress; exit 130' INT TERM
fi

# ---- 覆盖率口径对齐（2026-12-06）----
# 为什么：CI 显式传 `-enableCodeCoverage YES`，本脚本原先不传 → 本地 test 的覆盖率
# 读数取决于 scheme 默认值 + 上一轮 profraw 残留，同一份代码两次可差 2pt（实测 66.52% vs
# 64.10%，差异集中在 App 启动路径）。本地与 CI 必须同一把尺：只在 test 子命令补该参数，
# build 不加（不拖慢日常构建）；调用方自己已传则不重复追加。
if [ "${1:-}" = "test" ]; then
  COVERAGE_FLAG_SET=0
  for ARG in "$@"; do
    case "$ARG" in
      -enableCodeCoverage|-enableCodeCoverage=*) COVERAGE_FLAG_SET=1 ;;
    esac
  done
  if [ "$COVERAGE_FLAG_SET" = "0" ]; then
    # bash 3.2（macOS /bin/bash）下 set -u + 空数组展开会报 unbound，故先判长度再追加。
    set -- "$@" -enableCodeCoverage YES
    echo "▶︎ 覆盖率：test 子命令自动补 -enableCodeCoverage YES（与 CI 同口径）"
  fi
fi

echo "▶︎ 共享 SPM 缓存：$SHARED_SPM"
echo "▶︎ DerivedData：$DERIVED_DATA"
echo "▶︎ 命令：xcodebuild $*"

# 原始输出落盘，终端只显示阶段级摘要 + 警告/错误。
LOG_DIR="${BUILD_DIR}/logs"
mkdir -p "${LOG_DIR}" || { echo "❌ 无法创建日志目录：${LOG_DIR}" >&2; exit 2; }
ACTION="${1:-build}"
LAUNCH_TS="$(date +%Y%m%d-%H%M%S)"
LOG="${LOG_DIR}/xcbuild-${ACTION}-${LAUNCH_TS}.log"
XCODEBEAUTIFY="$(command -v xcbeautify 2>/dev/null || true)"
STARTED_AT="$(date +%s)"
start_progress

# ⚠️ 不能用 exec：exec 会替换 shell 进程 → EXIT trap 不执行 → 锁永不释放
# （2026-09-13 实测：冒烟测试后 /tmp/tingfi-xcbuild.lock 残留）。
# set -e 下管道非零会直接退出，这里关掉 errexit 以取 PIPESTATUS[0] 做真实退出码。
set +e
if [ -n "${XCODEBEAUTIFY}" ]; then
  if [ "${SHOW_PROGRESS}" -eq 1 ]; then
    xcodebuild \
      -clonedSourcePackagesDirPath "${SHARED_SPM}" \
      -derivedDataPath "${DERIVED_DATA}" \
      "$@" 2>&1 | tee "${LOG}" | "${XCODEBEAUTIFY}" --quiet --disable-logging --disable-colored-output | emit_lines
    status=${PIPESTATUS[0]}
  else
    xcodebuild \
      -clonedSourcePackagesDirPath "${SHARED_SPM}" \
      -derivedDataPath "${DERIVED_DATA}" \
      "$@" 2>&1 | tee "${LOG}" | "${XCODEBEAUTIFY}" --quiet --disable-logging --disable-colored-output
    status=${PIPESTATUS[0]}
  fi
else
  if [ "${SHOW_PROGRESS}" -eq 1 ]; then
    xcodebuild \
      -clonedSourcePackagesDirPath "${SHARED_SPM}" \
      -derivedDataPath "${DERIVED_DATA}" \
      -quiet \
      "$@" 2>&1 | tee "${LOG}" | emit_lines
    status=${PIPESTATUS[0]}
  else
    xcodebuild \
      -clonedSourcePackagesDirPath "${SHARED_SPM}" \
      -derivedDataPath "${DERIVED_DATA}" \
      -quiet \
      "$@" 2>&1 | tee "${LOG}"
    status=${PIPESTATUS[0]}
  fi
fi
set -e
stop_progress
ELAPSED=$(( $(date +%s) - STARTED_AT ))

if [ "${status}" -eq 0 ]; then
  echo "✅ xcodebuild 成功（${ELAPSED}s）｜日志：${LOG}"
else
  echo "❌ xcodebuild 失败（exit ${status}，${ELAPSED}s）｜完整日志：${LOG}"
  grep -E 'error:' "${LOG}" | head -n 30 || true
  exit "${status}"
fi

# ---- 成品汇总（仅 build 动作）----
# 所有 .app 统一复制到 <build>/Products/<sdk>/<Config>/，保留签名/扩展属性；
# test / build-for-testing 不复制，避免测试构建污染成品目录。
COPY_FAILED=0
if [ "${1:-}" = "build" ]; then
  CONFIG="Debug"
  PREV=""
  for ARG in "$@"; do
    if [ "$PREV" = "-configuration" ]; then CONFIG="$ARG"; fi
    case "$ARG" in
      -configuration=*) CONFIG="${ARG#-configuration=}" ;;
    esac
    PREV="$ARG"
  done

  SDK=""
  case " $* " in
    *"iOS Simulator"*|*"-sdk iphonesimulator"*) SDK="iphonesimulator" ;;
    *"-sdk iphoneos"*|*"platform=iOS"*|*"id="*) SDK="iphoneos" ;;
    *"macOS"*|*"-sdk macosx"*) SDK="macosx" ;;
  esac

  if [ -n "$SDK" ]; then
    if [ "$SDK" = "macosx" ]; then
      SRC_PRODUCTS="$DERIVED_DATA/Build/Products/$CONFIG"
    else
      SRC_PRODUCTS="$DERIVED_DATA/Build/Products/$CONFIG-$SDK"
    fi
    DEST_DIR="${BUILD_DIR}/Products/${SDK}/${CONFIG}"
    FOUND=0
    for APP in "${SRC_PRODUCTS}"/*.app; do
      [ -d "${APP}" ] || continue
      FOUND=1
      DEST_APP="${DEST_DIR}/$(basename "${APP}")"
      # 目标目录建不出来（例如 Products 被占成普通文件 / 权限问题）按失败处理，
      # 不能因为「后面还有 ditto 兜着」就继续往下打印成功。
      if ! mkdir -p "${DEST_DIR}"; then
        echo "❌ 复制成品失败：${APP} → ${DEST_APP}（无法创建目录 ${DEST_DIR}）" >&2
        COPY_FAILED=$((COPY_FAILED + 1))
        continue
      fi
      DITTO_STATUS=0
      ditto "${APP}" "${DEST_APP}" || DITTO_STATUS=$?
      if [ "${DITTO_STATUS}" -ne 0 ]; then
        echo "❌ 复制成品失败：${APP} → ${DEST_APP}（ditto exit ${DITTO_STATUS}）" >&2
        COPY_FAILED=$((COPY_FAILED + 1))
        continue
      fi
      # ditto 成功也不等于成品可用：主可执行文件缺失的空壳 .app 同样要拦。
      # 可执行文件位置随 SDK 变：macOS 在 Contents/MacOS/，iOS 在 bundle 根目录
      # （<产品名>.app/<产品名>，现为 TingFi.app/TingFi）—— 写死 macOS 布局会把所有 iOS 构建误报成失败。
      APP_EXEC=""
      if [ "${SDK}" = "macosx" ]; then
        for EXEC in "${DEST_APP}/Contents/MacOS/"*; do
          if [ -f "${EXEC}" ] && [ -x "${EXEC}" ]; then
            APP_EXEC="${EXEC}"
            break
          fi
        done
      else
        APP_BUNDLE="$(basename "${DEST_APP}" .app)"
        if [ -f "${DEST_APP}/${APP_BUNDLE}" ] && [ -x "${DEST_APP}/${APP_BUNDLE}" ]; then
          APP_EXEC="${DEST_APP}/${APP_BUNDLE}"
        fi
      fi
      if [ -n "${APP_EXEC}" ]; then
        echo "✅ 成品：${DEST_APP}"
      elif [ "${SDK}" = "macosx" ]; then
        echo "❌ 复制成品失败：${APP} → ${DEST_APP}（缺少 Contents/MacOS 可执行文件）" >&2
        COPY_FAILED=$((COPY_FAILED + 1))
      else
        echo "❌ 复制成品失败：${APP} → ${DEST_APP}（缺少 bundle 根目录可执行文件 ${APP_BUNDLE}）" >&2
        COPY_FAILED=$((COPY_FAILED + 1))
      fi
    done
    if [ "${FOUND}" = "0" ]; then
      echo "⚠️  未在 ${SRC_PRODUCTS} 找到 .app（跳过成品复制）" >&2
    fi
  fi
fi

# exit 4：构建本身可能已经成功，但成品没落地 —— 下游（build-app.sh / 手工取包）
# 必须能发现，不能用「xcodebuild 返回 0」当成「包好了」。
if [ "${COPY_FAILED}" -ne 0 ]; then
  echo "❌ 成品复制失败 ${COPY_FAILED} 个（详见上面的 ❌ 行），退出码 4" >&2
  exit 4
fi
