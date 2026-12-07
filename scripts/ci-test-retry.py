#!/usr/bin/env python3
"""CI flake salvage: 首跑失败就整轮重跑一次，只有仍然失败才算红。

背景（2026-12-07 用户要求「先做 CI 中的 flake」）：swift job 的 Test 步骤一旦有一个
用例抖动，整条 job 直接红，真回归与假红混在一起。逐个修用例解决不了「下一次抖动」，
所以在 CI 层加一层显式重跑：首跑失败 -> 用**同一套参数整轮重跑** -> 仍失败才判红，
恢复的用例以 ::warning title=Flaky test:: 标出（不静默）。

═══ 为什么是整轮重跑，而不是按用例重跑（2026-12-07 实测，必读）═══
最初版本用 per-test 过滤重跑失败用例，实测在本项目工具链（Xcode 27.2 + Swift Testing）
**不生效**，会「0 个测试执行」而退出码仍为 0 —— 那是假绿，比假红更糟：

    xcodebuild test -only-testing:TingFiTests/ActionButtonStyleTests/defaultsToIcon()
      -> Executed 0 tests
    xcodebuild test -only-testing:TingFiTests/CarPlayLyricsTests/currentLineTextPicksActiveLine()
      -> Executed 0 tests
    xcodebuild -enumerate-tests 给出的是 TingFi/TingFiTests/Suite/case() 形态：
      带 plan 前缀（TingFi/TingFiTests/...）直接 exit 70；带 bundle 前缀仍是 0 执行。

结论：本项目只用「整轮重跑」（base 里本来就有 -only-testing:TingFiTests，CI 实测跑全量），
并且必须校验「重跑真的执行了测试」，否则 exit 1（无法判定，绝不绿）。

      I = 首跑失败集，R = 最后一轮重跑失败集
      recovered    = I − R
      stillFailing = R（含 newFailures —— 重跑里新冒出来的失败同样算红）
      newFailures  = R − I

用法：
    python3 scripts/ci-test-retry.py \
        --result "$RUNNER_TEMP/tingfi-tests.xcresult" \
        --log /tmp/xcodebuild-ios.log \
        --report "$RUNNER_TEMP/flake-report.json" \
        -- xcodebuild test -project TingFi.xcodeproj -scheme TingFi ...

失败来源（按优先级，全部可容错）：
  1. xcresult：xcrun xcresulttool get test-results tests    （本机 Xcode 27.2 实测字段见解析函数）
  2. xcresult：xcrun xcresulttool get test-results summary  （testFailures[]，字段更稳）
  3. 日志：xcodebuild 的「Failing tests:」段

退出码：0 = 全部恢复（或本来就没有失败）；2 = 仍有失败（含重跑新增）；
        1 = 用法/工具错误、重跑 0 个测试执行、或无法判定（绝不静默变绿）。
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

EXIT_OK = 0
EXIT_USAGE = 1
EXIT_STILL_FAILING = 2

WHOLE_SUITE = "<whole-suite-rerun>"


class ToolError(Exception):
    """工具/环境错误（命令不存在等）：按退出码 1 处理，绝不能当成「恢复了」。"""


# ---------------------------------------------------------------------------
# 解析：xcresult / 日志 -> 规范化测试标识
# ---------------------------------------------------------------------------

def _as_list(value):
    if not value:
        return []
    if isinstance(value, dict):
        return [value]
    return list(value)


def normalize_identifier(raw, bundle=None):
    """把各种形态的测试标识规范成 -only-testing 能吃的 <bundle>/<suite>/<case>。"""
    ident = (raw or "").strip()
    if not ident:
        return ""
    # 新版 xcresulttool 的 nodeIdentifierURL：test://com.apple.xcode/<plan>/<bundle>/<suite>/<case>
    if ident.startswith("test://"):
        rest = ident.split("://", 1)[1]          # com.apple.xcode/<plan>/<bundle>/...
        parts = rest.split("/")[1:]              # 去掉 com.apple.xcode
        if bundle and bundle in parts:
            ident = "/".join(parts[parts.index(bundle) + 1:])
        elif len(parts) >= 3:
            bundle = bundle or parts[1]
            ident = "/".join(parts[2:])
        else:
            ident = "/".join(parts)
    if ident.endswith("()"):
        ident = ident[:-2]
    if bundle and ident and not ident.startswith(bundle + "/"):
        ident = bundle + "/" + ident
    return ident


def _failure_message(node):
    msgs = []
    for child in _as_list(node.get("children") or node.get("nodes")):
        ntype = str(child.get("nodeType") or child.get("type") or "").lower()
        text = child.get("name") or child.get("failureMessage") or child.get("message")
        if text and ("failure" in ntype or "issue" in ntype or ntype == ""):
            msgs.append(str(text))
    return " | ".join(msgs)


def failures_from_tests_payload(payload):
    """解析 xcresulttool get test-results tests 的 JSON（testNodes 树）。

    本机 Xcode 27.2 实测结构（/tmp/cov-r2c-full.xcresult）：
      {"testNodes": [{"nodeType": "Test Plan", "result": "Failed", "children": [
          {"nodeType": "Unit test bundle", "name": "TingFiTests", "children": [
             {"nodeType": "Test Suite", "name": "LibraryBackupImportTests", "children": [
                {"nodeType": "Test Case", "name": "SQLite 快照…",
                 "nodeIdentifier": "LibraryBackupImportTests/snapshotAndRestore()",
                 "nodeIdentifierURL": "test://com.apple.xcode/TingFi/TingFiTests/...",
                 "result": "Failed", "children": [{"nodeType": "Failure Message", "name": "…"}]}]}]}]}]}
    注意：节点自身的 nodeIdentifier 不含 bundle 名，必须靠祖先 "…bundle" 节点（或 URL）补前缀。
    """
    found = []

    def walk(node, bundle):
        ntype = str(node.get("nodeType") or node.get("type") or "")
        ntype_l = ntype.lower()
        name = str(node.get("name") or "")
        child_bundle = bundle
        if "bundle" in ntype_l and name:
            child_bundle = name
        status = str(node.get("result") or node.get("testStatus") or node.get("status") or "")
        is_case = ("test case" in ntype_l or ntype_l in ("test", "testcase")) \
            or ("nodeIdentifier" in node and "case" in ntype_l)
        if is_case and status.lower() in ("failed", "failure"):
            raw = node.get("nodeIdentifier") or node.get("testIdentifier") or node.get("nodeIdentifierURL") or name
            ident = normalize_identifier(raw, child_bundle)
            if ident:
                found.append({
                    "identifier": ident,
                    "name": name,
                    "failure": _failure_message(node),
                    "source": "xcresult-tests",
                })
        for child in _as_list(node.get("children") or node.get("nodes")):
            if isinstance(child, dict):
                walk(child, child_bundle)

    roots = payload.get("testNodes") if isinstance(payload, dict) else None
    if roots is None and isinstance(payload, dict):
        roots = payload.get("tests")
    for root in _as_list(roots):
        if isinstance(root, dict):
            walk(root, None)

    # 旧版 / 扁平结构兜底：{"tests": [{"identifier": "...", "testStatus": "Failure"}]}
    if not found and isinstance(payload, dict):
        for item in _as_list(payload.get("tests")):
            if not isinstance(item, dict):
                continue
            status = str(item.get("testStatus") or item.get("result") or item.get("status") or "")
            if status.lower() not in ("failed", "failure"):
                continue
            ident = normalize_identifier(
                item.get("identifier") or item.get("testIdentifier") or item.get("nodeIdentifier"),
                item.get("targetName") or item.get("bundleName"),
            )
            if ident:
                found.append({
                    "identifier": ident,
                    "name": str(item.get("name") or ""),
                    "failure": str(item.get("failureText") or ""),
                    "source": "xcresult-tests-flat",
                })
    return found


def failures_from_summary_payload(payload):
    """解析 xcresulttool get test-results summary 的 testFailures[]。

    实测字段：{"testIdentifierString": "Class/method()", "testIdentifierURL": "test://...",
               "targetName": "TingFiTests", "testName": "…", "failureText": "…"}
    """
    found = []
    if not isinstance(payload, dict):
        return found
    for item in _as_list(payload.get("testFailures")):
        if not isinstance(item, dict):
            continue
        target = item.get("targetName") or item.get("bundleName")
        ident = normalize_identifier(
            item.get("testIdentifierString") or item.get("testIdentifier")
            or item.get("testIdentifierURL"),
            target,
        )
        if ident:
            found.append({
                "identifier": ident,
                "name": str(item.get("testName") or ""),
                "failure": str(item.get("failureText") or ""),
                "source": "xcresult-summary",
            })
    return found


def parse_failing_tests_log(text):
    """解析 xcodebuild 日志里的「Failing tests:」段。

    形如：
        Failing tests:
            TingFiTests:
                LibraryBackupImportTests.snapshotAndRestore()
    缩进两层的「bundle.Class.method()」转成 -only-testing 口径的 bundle/Class/method。
    """
    found = []
    in_section = False
    target = None
    for raw_line in text.splitlines():
        stripped = raw_line.strip()
        if not stripped:
            if in_section and target:
                continue
            continue
        if stripped == "Failing tests:":
            in_section = True
            target = None
            continue
        if not in_section:
            continue
        indent = len(raw_line) - len(raw_line.lstrip("\t"))
        if indent == 0:
            # 段外内容：段落结束
            in_section = False
            target = None
            continue
        if indent <= 1:
            if stripped.endswith(":"):
                target = stripped[:-1].strip()
                continue
            if "|" in stripped:  # 老格式 "TingFiTests | Class.method"
                target = stripped.split("|")[0].strip()
            continue
        if "|" in stripped:
            bundle, rest = [p.strip() for p in stripped.split("|", 1)]
        else:
            bundle, rest = target, stripped
        if not rest:
            continue
        # Class.method() -> Class/method
        case = rest.split()[0]
        if case.endswith("()"):
            case = case[:-2]
        if "." in case:
            cls, meth = case.rsplit(".", 1)
            case = cls + "/" + meth
        ident = normalize_identifier(case, bundle)
        if ident:
            found.append({
                "identifier": ident,
                "name": rest,
                "failure": "",
                "source": "xcodebuild-log",
            })
    return found


def _dedupe(failures):
    seen = set()
    out = []
    for item in failures:
        ident = item["identifier"]
        if ident in seen:
            continue
        seen.add(ident)
        out.append(item)
    return out


# ---------------------------------------------------------------------------
# xcresult 读取（子进程），可注入以便自测
# ---------------------------------------------------------------------------

def _run_json(argv):
    proc = subprocess.run(argv, capture_output=True, text=True)
    if proc.returncode != 0:
        return None, (proc.stderr or proc.stdout or "").strip()[:400]
    try:
        return json.loads(proc.stdout), None
    except json.JSONDecodeError as exc:
        return None, "JSON 解析失败: %s" % exc


def read_xcresult_failures(result_path):
    """按 tests -> summary 的顺序读失败用例；返回 (failures, notes)。"""
    notes = []
    if not result_path or not os.path.exists(result_path):
        return [], ["xcresult 不存在：%s" % result_path]
    payload, err = _run_json([
        "xcrun", "xcresulttool", "get", "test-results", "tests",
        "--path", result_path, "--format", "json",
    ])
    if payload is not None:
        found = _dedupe(failures_from_tests_payload(payload))
        if found:
            return found, notes
        notes.append("tests 命令没有失败节点")
    else:
        notes.append("tests 命令失败：%s" % err)

    payload, err = _run_json([
        "xcrun", "xcresulttool", "get", "test-results", "summary",
        "--path", result_path, "--format", "json",
    ])
    if payload is not None:
        found = _dedupe(failures_from_summary_payload(payload))
        if found:
            return found, notes
        notes.append("summary 没有 testFailures")
    else:
        notes.append("summary 命令失败：%s" % err)
    return [], notes


def tests_ran_signals(result_path, log_path):
    """是否有「测试真的跑过」的证据（用于区分「用例抖动」和「编译就红了」）。"""
    if log_path and os.path.exists(log_path):
        try:
            with open(log_path, "r", encoding="utf-8", errors="replace") as fh:
                text = fh.read()
        except OSError:
            text = ""
        if any(marker in text for marker in ("Testing started", "TEST FAILED", "TEST SUCCEEDED")):
            return True
    return bool(result_path and os.path.isdir(result_path))


def collect_failures(result_path, log_path, reader=None):
    """首跑失败清单：xcresult 优先，日志回退。返回 (failures, notes)。"""
    notes = []
    reader = reader or read_xcresult_failures
    found, sub_notes = reader(result_path)
    notes.extend(sub_notes)
    if found:
        return found, notes
    if log_path and os.path.exists(log_path):
        try:
            with open(log_path, "r", encoding="utf-8", errors="replace") as fh:
                text = fh.read()
        except OSError as exc:
            notes.append("日志读取失败：%s" % exc)
            text = ""
        found = _dedupe(parse_failing_tests_log(text))
        if found:
            notes.append("改用 xcodebuild 日志解析失败用例")
            return found, notes
        notes.append("日志里没有 Failing tests 段")
    elif log_path:
        notes.append("日志不存在：%s" % log_path)
    return [], notes


# ---------------------------------------------------------------------------
# 「测试真的跑过」判定（堵假绿口子）
# ---------------------------------------------------------------------------

def _read_log_text(log_path):
    if not log_path or not os.path.exists(log_path):
        return None
    try:
        with open(log_path, "r", encoding="utf-8", errors="replace") as fh:
            return fh.read()
    except OSError:
        return None


NO_TESTS_MARKERS = ("Executed 0 tests", "Test run with 0 tests")
SUCCESS_MARKERS = ("Testing started", "TEST SUCCEEDED")


def rerun_evidence(log_path, result_path, counts=None):
    """重跑是否「真的执行了测试」。返回 (ok, reason)。

    为什么必须有这条（2026-12-07 实测，Xcode 27.2 + Swift Testing）：
      xcodebuild test -only-testing:TingFiTests/ActionButtonStyleTests/defaultsToIcon()
      → 日志「Executed 0 tests」、退出码 0（0 个测试也算成功）。
    也就是说「退出码 0」不足以证明恢复，必须看到测试真的跑过，否则就是假绿。

    判据（从严）：
      1) 日志缺失 → 无法判定；
      2) 日志出现 Executed 0 tests / Test run with 0 tests → 没跑起来。
         ⚠️ 这里刻意「从严」：0 个用例的那次运行**照样**会打印 Testing started 和
         ** TEST SUCCEEDED **（实测日志就是这样），所以不能拿这两个标记去反证「跑过」；
         只有执行计数是决定性的。
      3) 能读到 xcresult summary 时再核一次 passed+failed > 0。
    """
    text = _read_log_text(log_path)
    if text is None:
        return False, "重跑日志缺失或不可读（%s），无法确认测试真的跑过" % (log_path or "未指定")
    if any(marker in text for marker in NO_TESTS_MARKERS):
        return False, "重跑日志显示 0 个用例执行（Executed 0 tests / Test run with 0 tests）"
    if counts is not None and counts[0] + counts[1] == 0:
        return False, "重跑结果包 0 个用例（passed+failed=0）"
    return True, ""


def read_summary_counts(result_path):
    """读 xcresult summary 的 (passedTests, failedTests)；读不到返回 None。"""
    if not result_path or not os.path.isdir(result_path):
        return None
    payload, _err = _run_json([
        "xcrun", "xcresulttool", "get", "test-results", "summary",
        "--path", result_path, "--format", "json",
    ])
    if not isinstance(payload, dict):
        return None
    try:
        return int(payload.get("passedTests") or 0), int(payload.get("failedTests") or 0)
    except (TypeError, ValueError):
        return None


# ---------------------------------------------------------------------------
# 整轮重跑编排（纯逻辑，可注入 attempt_fn）
# ---------------------------------------------------------------------------

def salvage(initial_ids, max_attempts, attempt_fn):
    """整轮重跑编排。attempt_fn(attempt) -> (failing_ids, rc)。

    分类口径（首跑失败集 I，最后一轮失败集 R）：
      recovered    = I − R
      stillFailing = R（含 newFailures —— 重跑里新冒出来的失败同样算红）
      newFailures  = R − I

    返回 (recovered, still_failing, new_failures, attempts, attempts_used)。
    """
    initial = list(initial_ids)
    known = set(initial)
    state = {}
    last_failing = set(initial)
    attempts_used = 0
    for attempt in range(1, max_attempts + 1):
        attempts_used = attempt
        remaining, rc = attempt_fn(attempt)
        remaining = set(remaining)
        if rc != 0 and not remaining:
            # 红了但解析不到具体用例（整包崩溃 / 构建后意外中断）：保守按已知用例全未恢复处理
            remaining = set(known)
        for ident in remaining:
            known.add(ident)
            state[ident] = {"attempts": attempt, "status": "failing"}
        for ident in list(state):
            if ident not in remaining and state[ident]["status"] == "failing":
                state[ident] = {"attempts": attempt, "status": "recovered"}
        last_failing = remaining
        if not remaining:
            break
    recovered = [i for i in initial if i not in last_failing]
    for ident in recovered:
        state.setdefault(ident, {"attempts": attempts_used, "status": "recovered"})
    still_failing = sorted(last_failing)
    new_failures = [i for i in still_failing if i not in set(initial)]
    return recovered, still_failing, new_failures, state, attempts_used


def strip_result_bundle(argv):
    """去掉基准命令里已带的 -resultBundlePath（每轮重跑要独立 bundle）。"""
    out = []
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg == "-resultBundlePath":
            i += 2
            continue
        if arg.startswith("-resultBundlePath="):
            i += 1
            continue
        out.append(arg)
        i += 1
    return out


def run_xcodebuild(argv, log_path):
    os.makedirs(os.path.dirname(log_path) or ".", exist_ok=True)
    with open(log_path, "w", encoding="utf-8", errors="replace") as fh:
        proc = subprocess.run(argv, stdout=fh, stderr=subprocess.STDOUT)
    return proc.returncode


def log_tail(path, lines=40):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            content = fh.readlines()
    except OSError:
        return ""
    return "".join(content[-lines:]).rstrip()


# ---------------------------------------------------------------------------
# 报告
# ---------------------------------------------------------------------------

def build_report(args, initial, recovered, still_failing, new_failures, attempts,
                 notes, attempts_used, retry_paths=None):
    retry_paths = retry_paths or []
    return {
        "resultPath": args.result,
        "logPath": args.log,
        "maxAttempts": args.max_attempts,
        "attemptsUsed": attempts_used,
        "mode": "whole-suite",
        "initialFailures": [f["identifier"] for f in initial],
        "recovered": recovered,
        "stillFailing": still_failing,
        "newFailures": new_failures,
        "attempts": attempts,
        "notes": notes,
        "retryResults": retry_paths,
        "lastRetryResult": retry_paths[-1] if retry_paths else "",
    }


TICK = chr(96)


def _code(value):
    """Markdown 行内代码（用 chr(96) 避免源码里出现转义反引号）。"""
    return TICK + str(value) + TICK


def report_markdown(report):
    lines = ["## CI flake salvage（整轮重跑）", ""]
    initial = report["initialFailures"]
    rows = list(initial)
    for ident in report.get("newFailures") or []:
        if ident not in rows:
            rows.append(ident)
    if not rows:
        lines.append("首跑没有失败用例，未触发重跑。")
        return "\n".join(lines) + "\n"
    lines.append("| 用例 | 结果 | 轮次 |")
    lines.append("| --- | --- | --- |")
    for ident in rows:
        info = report["attempts"].get(ident) or {}
        status = info.get("status", "not-retried")
        if ident in (report.get("newFailures") or []):
            label = "❌ 重跑新失败"
        elif status == "recovered":
            label = "✅ 重跑通过（flake）"
        elif status == "failing":
            label = "❌ 仍失败"
        else:
            label = status
        lines.append("| %s | %s | %s |" % (_code(ident), label, info.get("attempts", "-")))
    lines.append("")
    if report["recovered"]:
        lines.append("**恢复（flake，已标 warning）：** " + ", ".join(_code(i) for i in report["recovered"]))
    if report["stillFailing"]:
        lines.append("**仍失败（真回归/未恢复）：** " + ", ".join(_code(i) for i in report["stillFailing"]))
    if report.get("newFailures"):
        lines.append("**重跑新增失败（并入判红）：** " + ", ".join(_code(i) for i in report["newFailures"]))
    for note in report["notes"]:
        lines.append("")
        lines.append("> 解析备注：%s" % note)
    return "\n".join(lines) + "\n"


def append_file(path, text):
    if not path:
        return
    with open(path, "a", encoding="utf-8") as fh:
        fh.write(text if text.endswith("\n") else text + "\n")


def write_github_output(path, kv):
    if not path:
        return
    with open(path, "a", encoding="utf-8") as fh:
        for key, value in kv.items():
            fh.write("%s=%s\n" % (key, value))


# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------

def execute(args, reader=None, runner=None, log_tail_fn=None, summary_counts_fn=None):
    reader = reader or read_xcresult_failures
    runner = runner or run_xcodebuild
    log_tail_fn = log_tail_fn or log_tail
    summary_counts_fn = summary_counts_fn or read_summary_counts

    initial, notes = collect_failures(args.result, args.log, reader=reader)
    base = strip_result_bundle(args.command)
    if not base:
        print("::error title=Flake salvage::缺少重跑命令（-- 之后要写完整的 xcodebuild 命令）")
        return EXIT_USAGE

    out_dir = os.path.dirname(os.path.abspath(args.result)) if args.result else tempfile.gettempdir()
    retry_paths = []

    if not initial:
        if not args.initial_failed:
            report = build_report(args, [], [], [], [], {}, notes, 0)
            _emit(report, args)
            print("首跑没有失败用例，无需重跑。")
            return EXIT_OK
        if not args.rerun_all_on_parse_failure:
            print("::error title=Flake salvage::首跑失败但解析不到失败用例（编译失败 / 结果包缺失），"
                  "无法判定是否 flake")
            for note in notes:
                print("  备注：%s" % note)
            return EXIT_USAGE
        if not tests_ran_signals(args.result, args.log):
            print("::error title=Flake salvage::解析不到失败用例、日志也没有测试运行证据"
                  "（Testing started / TEST FAILED），像是编译就红了 -> 不重跑，按失败处理")
            return EXIT_USAGE
        print("⚠️ 解析不到失败用例，但测试确实跑过（整包崩溃类抖动）-> 整轮重跑一次")
        initial = [{"identifier": WHOLE_SUITE, "name": WHOLE_SUITE, "failure": "", "source": "fallback"}]

    def attempt_fn(attempt):
        bundle = os.path.join(out_dir, "flake-retry-attempt-%d.xcresult" % attempt)
        if os.path.isdir(bundle):
            shutil.rmtree(bundle)
        # 原样执行基准命令（不追加 -only-testing：Xcode 27.2 + Swift Testing 下 per-test
        # 过滤会变成「Executed 0 tests」，见脚本头实测），只替换结果包路径。
        argv = list(base) + ["-resultBundlePath", bundle]
        retry_log = os.path.join(out_dir, "xcodebuild-retry-%d.log" % attempt)
        print("── 第 %d 轮整轮重跑：%s" % (attempt, bundle))
        try:
            rc = runner(argv, retry_log)
        except OSError as exc:
            print("::error title=Flake salvage::无法执行重跑命令：%s" % exc)
            raise ToolError(str(exc))
        retry_paths.append(bundle)
        print("   退出码 %d，日志 %s" % (rc, retry_log))

        ok, reason = rerun_evidence(retry_log, bundle, summary_counts_fn(bundle))
        if not ok:
            print("::error title=Flake salvage::重跑没有执行任何测试（%s）——按无法判定处理" % reason)
            raise ToolError(reason)
        if rc == 0:
            return set(), rc
        found, _notes = collect_failures(bundle, retry_log, reader=reader)
        remaining = {item["identifier"] for item in found}
        if not remaining:
            print("::warning title=Flake salvage::重跑失败且解析不到具体用例，按已知用例全未恢复处理")
            print(log_tail_fn(retry_log))
        return remaining, rc

    try:
        recovered, still_failing, new_failures, state, attempts_used = salvage(
            [f["identifier"] for f in initial], args.max_attempts, attempt_fn
        )
    except ToolError:
        return EXIT_USAGE

    report = build_report(args, initial, recovered, still_failing, new_failures, state,
                          notes, attempts_used, retry_paths)
    _emit(report, args)

    if recovered:
        for ident in recovered:
            if args.annotations:
                print("::warning title=Flaky test::%s 首跑失败、整轮重跑通过（flake，不是回归）" % ident)
            else:
                print("⚠️ flake: %s 首跑失败、整轮重跑通过" % ident)
    if still_failing:
        extra = ""
        if new_failures:
            extra = "（其中 %d 个是重跑新增：%s）" % (len(new_failures), ", ".join(new_failures))
        print("::error title=Tests failed::整轮重跑后仍未通过 %d 个用例：%s%s"
              % (len(still_failing), ", ".join(still_failing), extra))
        return EXIT_STILL_FAILING
    print("✅ 全部恢复：%d 个 flake 用例在整轮重跑中通过" % len(recovered))
    return EXIT_OK


def _emit(report, args):
    markdown = report_markdown(report)
    sys.stdout.write(markdown)
    if args.report:
        os.makedirs(os.path.dirname(os.path.abspath(args.report)) or ".", exist_ok=True)
        with open(args.report, "w", encoding="utf-8") as fh:
            json.dump(report, fh, ensure_ascii=False, indent=2)
            fh.write("\n")
    append_file(args.summary_file, markdown)
    recovered, failing = report["recovered"], report["stillFailing"]
    kv = {
        "all-recovered": "true" if (recovered and not failing) else "false",
        "recovered-count": len(recovered),
        "still-failing-count": len(failing),
    }
    if failing:
        kv["failed-tests"] = ",".join(failing)
        if report.get("newFailures"):
            kv["new-failures"] = ",".join(report["newFailures"])
    last_retry = report.get("lastRetryResult") or ""
    if last_retry and os.path.isdir(last_retry):
        kv["last-result"] = last_retry
    write_github_output(args.github_output, kv)


# ---------------------------------------------------------------------------
# 自测（内联 fixture，无需真实 xcresult）
# ---------------------------------------------------------------------------

FIXTURE_TESTS = {
    "devices": [{"deviceName": "iPhone 18 Pro", "platform": "iOS Simulator"}],
    "testNodes": [{
        "nodeType": "Test Plan", "name": "TingFi", "result": "Failed", "children": [{
            "nodeType": "Unit test bundle", "name": "TingFiTests", "result": "Failed", "children": [{
                "nodeType": "Test Suite", "name": "AlphaTests", "result": "Failed", "children": [{
                    "nodeType": "Test Case", "name": "one()",
                    "nodeIdentifier": "AlphaTests/one()",
                    "nodeIdentifierURL": "test://com.apple.xcode/TingFi/TingFiTests/AlphaTests/one()",
                    "result": "Failed",
                    "children": [{"nodeType": "Failure Message", "name": "Expectation failed: 1 == 2"}],
                }, {
                    "nodeType": "Test Case", "name": "healthy()",
                    "nodeIdentifier": "AlphaTests/healthy()",
                    "nodeIdentifierURL": "test://com.apple.xcode/TingFi/TingFiTests/AlphaTests/healthy()",
                    "result": "Passed",
                }],
            }, {
                "nodeType": "Test Suite", "name": "BetaTests", "children": [{
                    "nodeType": "Test Case", "name": "two()",
                    "nodeIdentifier": "BetaTests/two()",
                    "nodeIdentifierURL": "test://com.apple.xcode/TingFi/TingFiTests/BetaTests/two()",
                    "result": "Failed",
                }],
            }],
        }],
    }],
}

FIXTURE_SUMMARY = {
    "result": "Failed",
    "failedTests": 1,
    "testFailures": [{
        "testIdentifierString": "BetaTests/two()",
        "testIdentifierURL": "test://com.apple.xcode/TingFi/TingFiTests/BetaTests/two()",
        "targetName": "TingFiTests",
        "testName": "two()",
        "failureText": "Expectation failed",
    }],
}

FIXTURE_LOG = """note: Building targets in dependency order
Testing started
Failing tests:
\tTingFiTests:
\t\tAlphaTests.one()
\t\tBetaTests.two()

** TEST FAILED **
"""

# 整轮重跑「真的跑了测试」的最小日志特征
LOG_RAN_OK = ("Testing started on 'iPhone 18 Pro'\n"
              "Executed 3345 tests, with 0 failures (0 unexpected) in 412.3 (412.3) seconds\n"
              "** TEST SUCCEEDED **\n")
# per-test 过滤失效时的特征（2026-12-07 实测）：注意它**同样**打印 TEST SUCCEEDED，
# 所以「退出码 0 + TEST SUCCEEDED」不足以证明跑过，必须看执行计数。
LOG_ZERO_TESTS = ("Testing started on 'iPhone 18 Pro'\n"
                  "Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.000) seconds\n"
                  "** TEST SUCCEEDED **\n")


def selftest():
    failures = []

    def check(name, ok, detail=""):
        if ok:
            print("  ✅ %s" % name)
        else:
            print("  ❌ %s %s" % (name, detail))
            failures.append(name)

    # 1. 树解析
    got = [f["identifier"] for f in failures_from_tests_payload(FIXTURE_TESTS)]
    check("tests 树解析出两个失败用例", got == ["TingFiTests/AlphaTests/one", "TingFiTests/BetaTests/two"], got)
    check("通过用例不进清单", "TingFiTests/AlphaTests/healthy" not in got, got)

    # 2. 反向自检
    mutated = json.loads(json.dumps(FIXTURE_TESTS))
    for suite in mutated["testNodes"][0]["children"][0]["children"]:
        for case in suite["children"]:
            if case.get("result") == "Failed":
                case["result"] = "Passed"
    got_mutated = failures_from_tests_payload(mutated)
    check("反向：改坏 fixture 后解析为空", got_mutated == [], got_mutated)

    # 3. summary 解析
    got_summary = [f["identifier"] for f in failures_from_summary_payload(FIXTURE_SUMMARY)]
    check("summary testFailures 解析", got_summary == ["TingFiTests/BetaTests/two"], got_summary)

    # 4. 日志回退解析
    got_log = [f["identifier"] for f in parse_failing_tests_log(FIXTURE_LOG)]
    check("日志 Failing tests 回退解析", got_log == ["TingFiTests/AlphaTests/one", "TingFiTests/BetaTests/two"], got_log)

    # 5. 默认只重跑 1 轮整轮
    check("--max-attempts 默认 1", parse_args(["--selftest"]).max_attempts == 1,
          parse_args(["--selftest"]).max_attempts)

    tmpdir = tempfile.mkdtemp(prefix="ci-retry-selftest-")
    try:
        result_dir = os.path.join(tmpdir, "first.xcresult")
        os.makedirs(result_dir)
        base_cmd = ["xcodebuild", "test", "-only-testing:TingFiTests"]

        def make_reader(initial_ids, rerun_ids):
            """首跑结果包返回 initial_ids，重跑结果包返回 rerun_ids。"""
            first = os.path.abspath(result_dir)

            def reader(path):
                ids = initial_ids if os.path.abspath(str(path)) == first else rerun_ids
                return [{"identifier": i, "name": "", "failure": "", "source": "fixture"} for i in ids], []
            return reader

        def make_runner(rc, log_text, seen=None):
            def runner(argv, log_path):
                if seen is not None:
                    seen.append(list(argv))
                with open(log_path, "w", encoding="utf-8") as fh:
                    fh.write(log_text)
                return rc
            return runner

        def run_case(name, initial_ids, rerun_rc, rerun_failing, log_text=LOG_RAN_OK,
                     max_attempts=1, extra_args=None, seen=None):
            argv = ["--result", result_dir, "--report", os.path.join(tmpdir, name + ".json"),
                    "--max-attempts", str(max_attempts), "--initial-failed"]
            argv += (extra_args or [])
            argv += ["--"] + base_cmd
            return execute(
                parse_args(argv),
                reader=make_reader(initial_ids, rerun_failing),
                runner=make_runner(rerun_rc, log_text, seen),
                summary_counts_fn=lambda p: None,
            )

        # 6. 全恢复 -> 0，且重跑命令原样（不追加 -only-testing）
        seen = []
        rc = run_case("all", ["TingFiTests/AlphaTests/one"], 0, [], seen=seen)
        report = json.load(open(os.path.join(tmpdir, "all.json"), encoding="utf-8"))
        check("全恢复退出码 0", rc == EXIT_OK, rc)
        check("recovered 记首跑失败用例", report["recovered"] == ["TingFiTests/AlphaTests/one"], report["recovered"])
        check("recovered 后 stillFailing 为空", report["stillFailing"] == [], report["stillFailing"])
        expected_argv = base_cmd + ["-resultBundlePath", os.path.join(tmpdir, "flake-retry-attempt-1.xcresult")]
        check("重跑命令原样（无追加 -only-testing）", seen and seen[0] == expected_argv, seen)
        check("重跑命令里 -only-testing 只出现基准那次", seen and sum(a.startswith("-only-testing") for a in seen[0]) == 1, seen)

        # 7. 仍有失败 -> 2
        rc = run_case("still", ["TingFiTests/BetaTests/two"], 65, ["TingFiTests/BetaTests/two"])
        report = json.load(open(os.path.join(tmpdir, "still.json"), encoding="utf-8"))
        check("仍有失败退出码 2", rc == EXIT_STILL_FAILING, rc)
        check("仍失败记入 stillFailing", report["stillFailing"] == ["TingFiTests/BetaTests/two"], report["stillFailing"])
        check("无新增失败", report["newFailures"] == [], report["newFailures"])

        # 8. 半恢复 -> 2（一个恢复、一个仍红）
        rc = run_case("half", ["TingFiTests/AlphaTests/one", "TingFiTests/BetaTests/two"], 65,
                      ["TingFiTests/BetaTests/two"])
        report = json.load(open(os.path.join(tmpdir, "half.json"), encoding="utf-8"))
        check("半恢复退出码 2", rc == EXIT_STILL_FAILING, rc)
        check("半恢复：恢复 1 个", report["recovered"] == ["TingFiTests/AlphaTests/one"], report["recovered"])

        # 9. 重跑新增失败 -> 2，并入 stillFailing
        rc = run_case("new", ["TingFiTests/AlphaTests/one"], 65,
                      ["TingFiTests/BetaTests/two", "TingFiTests/GammaTests/three"])
        report = json.load(open(os.path.join(tmpdir, "new.json"), encoding="utf-8"))
        check("新增失败退出码 2", rc == EXIT_STILL_FAILING, rc)
        check("新增失败单独列出", report["newFailures"] == ["TingFiTests/BetaTests/two", "TingFiTests/GammaTests/three"],
              report["newFailures"])
        check("新增失败并入 stillFailing", report["stillFailing"] == report["newFailures"], report["stillFailing"])
        check("新增失败时原失败仍算恢复", report["recovered"] == ["TingFiTests/AlphaTests/one"], report["recovered"])

        # 10. 0 个测试执行 -> 1（绝不假绿）
        rc = run_case("zero", ["TingFiTests/AlphaTests/one"], 0, [], log_text=LOG_ZERO_TESTS)
        check("重跑 0 执行退出码 1", rc == EXIT_USAGE, rc)
        check("0 执行不产出 report", not os.path.exists(os.path.join(tmpdir, "zero.json")), "report 被写了")

        # 11. rerun-evidence 直接单测
        check("evidence: Executed 0 tests（即便有 TEST SUCCEEDED）-> 无证据", rerun_evidence(
            _write_tmp(tmpdir, "z1.log", LOG_ZERO_TESTS), None, None)[0] is False, "")
        check("evidence: 正常跑过 -> 有证据", rerun_evidence(
            _write_tmp(tmpdir, "z2.log", LOG_RAN_OK), None, None)[0] is True, "")
        check("evidence: 日志缺失 -> 无证据", rerun_evidence(os.path.join(tmpdir, "nope.log"), None, None)[0] is False, "")
        check("evidence: 结果包 0 用例 -> 无证据", rerun_evidence(
            _write_tmp(tmpdir, "z3.log", LOG_RAN_OK), None, (0, 0))[0] is False, "")

        # 12. 日志回退（xcresult 读不到）+ 整轮重跑通过 -> 0
        log_path = _write_tmp(tmpdir, "build.log", FIXTURE_LOG)
        argv = ["--result", os.path.join(tmpdir, "missing.xcresult"), "--log", log_path,
                "--report", os.path.join(tmpdir, "logfallback.json"), "--initial-failed",
                "--"] + base_cmd
        rc = execute(parse_args(argv), reader=lambda p: ([], ["fixture: 无结果"]),
                     runner=make_runner(0, LOG_RAN_OK), summary_counts_fn=lambda p: None)
        report = json.load(open(os.path.join(tmpdir, "logfallback.json"), encoding="utf-8"))
        check("日志回退全恢复退出码 0", rc == EXIT_OK, rc)
        check("日志回退解析出 2 个用例", len(report["initialFailures"]) == 2, report["initialFailures"])

        # 13. 首跑失败但解析不到用例、且无测试运行证据 -> 1
        empty = os.path.join(tmpdir, "empty.xcresult")
        os.makedirs(empty)
        argv = ["--result", empty, "--report", os.path.join(tmpdir, "noevidence.json"),
                "--initial-failed", "--"] + base_cmd
        rc = execute(parse_args(argv), reader=lambda p: ([], ["fixture: 无结果"]),
                     runner=make_runner(0, LOG_RAN_OK), summary_counts_fn=lambda p: None)
        check("解析不到用例且无证据 -> 1", rc == EXIT_USAGE, rc)

        # 14. 整包崩溃：解析不到用例但有运行证据 + 允许整轮重跑 -> 重跑通过即 0
        argv = ["--result", empty, "--report", os.path.join(tmpdir, "whole.json"),
                "--initial-failed", "--rerun-all-on-parse-failure", "--"] + base_cmd
        rc = execute(parse_args(argv), reader=lambda p: ([], ["fixture: 无结果"]),
                     runner=make_runner(0, LOG_RAN_OK), summary_counts_fn=lambda p: None)
        report = json.load(open(os.path.join(tmpdir, "whole.json"), encoding="utf-8"))
        check("整包崩溃整轮重跑通过 = 0", rc == EXIT_OK, rc)
        check("整轮重跑记为 whole-suite", report["recovered"] == [WHOLE_SUITE], report["recovered"])

        # 15. 命令不存在 -> 1
        argv = ["--result", result_dir, "--report", os.path.join(tmpdir, "bad.json"),
                "--initial-failed", "--", "/nonexistent-xcodebuild-xyz"]
        rc = execute(parse_args(argv), reader=make_reader(["TingFiTests/A"], []),
                     summary_counts_fn=lambda p: None)
        check("命令不存在退出码 1", rc == EXIT_USAGE, rc)

        # 16. markdown 口径
        md = report_markdown(json.load(open(os.path.join(tmpdir, "new.json"), encoding="utf-8")))
        check("summary 含 flake 与新增失败行", "重跑通过" in md and "重跑新失败" in md, md)
    finally:
        shutil.rmtree(tmpdir, ignore_errors=True)

    if failures:
        print("\n❌ selftest 失败 %d 项：%s" % (len(failures), ", ".join(failures)))
        return EXIT_USAGE
    print("\n✅ selftest 全部通过（含反向自检）")
    return EXIT_OK


def _write_tmp(tmpdir, name, text):
    path = os.path.join(tmpdir, name)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(text)
    return path


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def parse_args(argv):
    parser = argparse.ArgumentParser(
        description="整轮重跑首跑失败的测试；只有仍失败（或无法证明跑过）才算红（flake salvage）。",
    )
    parser.add_argument("--result", help="首跑的 xcresult 路径（主要来源）")
    parser.add_argument("--log", help="xcodebuild 日志路径（回退：解析 Failing tests 段）")
    parser.add_argument("--report", help="输出 JSON 报告路径")
    parser.add_argument("--max-attempts", type=int, default=1,
                        help="最多整轮重跑次数（默认 1；整轮重跑很贵，非必要不要调大）")
    parser.add_argument("--summary-file", help="追加 Markdown 的文件（通常 $GITHUB_STEP_SUMMARY）")
    parser.add_argument("--github-output", help="写入 step output 的文件（通常 $GITHUB_OUTPUT）")
    parser.add_argument("--annotations", action="store_true", help="输出 ::warning title=Flaky test:: 注解")
    parser.add_argument("--initial-failed", action="store_true",
                        help="首跑已知失败：解析不到失败用例时按错误退出（绝不静默变绿）")
    parser.add_argument("--rerun-all-on-parse-failure", action="store_true",
                        help="解析不到具体用例时整轮重跑一次（用于 Siri bundle 崩溃这类无用例级结果的抖动）")
    parser.add_argument("--selftest", action="store_true", help="跑内置 fixture 自测")
    parser.add_argument("command", nargs=argparse.REMAINDER,
                        help="-- 之后是重跑基准命令（原样执行，脚本只追加 -resultBundlePath）")
    args = parser.parse_args(argv)
    if args.command and args.command[0] == "--":
        args.command = args.command[1:]
    return args


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    args = parse_args(argv)
    if args.selftest:
        return selftest()
    if not args.command:
        print("::error title=Flake salvage::缺少重跑命令：-- 之后要写完整的 xcodebuild 命令")
        return EXIT_USAGE
    if args.max_attempts < 1:
        print("::error title=Flake salvage::--max-attempts 必须 >= 1")
        return EXIT_USAGE
    if not args.result and not args.log:
        print("::error title=Flake salvage::至少给 --result 或 --log")
        return EXIT_USAGE
    try:
        return execute(args)
    except ToolError:
        return EXIT_USAGE
    except Exception as exc:  # noqa: BLE001 - 任何意外都必须红，不能静默变绿
        print("::error title=Flake salvage::脚本异常：%r" % (exc,))
        return EXIT_USAGE


if __name__ == "__main__":
    sys.exit(main())
