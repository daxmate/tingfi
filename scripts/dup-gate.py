#!/usr/bin/env python3
"""重复代码门禁：按用户口径统计 jscpd 精确克隆，排除 macOS↔iOS 平台双胞胎。

统计口径（2026-12-06 用户拍板，唯一正本）：
- 一对 clone 里，一侧路径在 TingFi/Mac/ 下、另一侧不在 TingFi/Mac/ 下
  → 计入「平台双胞胎」，从门禁指标里**排除**（macOS 与 iOS 的对称视图不算重复）。
- 两侧都在 TingFi/Mac/ 下，或两侧都不在 → 正常计入。
- 同文件内的 clone（如 EQCurveGraph.swift 内部两段）不属于平台双胞胎，照常计入。

输入是 jscpd --reporters json 的产出；参数固定 min-tokens 50 / min-lines 5 /
pattern TingFi/**/*.swift，由 scripts/run-dup-check.sh 钉死（工具版本 5.4.3）。
参数必须钉死的原因：同一份代码 min-tokens 30→100 时重复率会在 4.90%→0.83% 之间漂移，
不锁参数数字就不可比（2026-12-06 试点实测）。

用法：
  python3 scripts/dup-gate.py --report out/jscpd-report.json --report-only
  python3 scripts/dup-gate.py --report out/jscpd-report.json --enforce
  python3 scripts/dup-gate.py --report out/jscpd-report.json --write-baseline
  python3 scripts/dup-gate.py --selftest

--report-only 永远 exit 0（观察期，CI 非阻塞用）；出错也打印原因，不静默。
--enforce 与 scripts/dup-baseline.json 比：
  ① 门禁口径重复率 > 基线 + 容差（默认 0.10pt）→ exit 1；
  ② 出现基线快照里没有的新 clone（按 clone 签名比对）→ exit 1。
克隆签名 = 文件对 + token 数 + 片段文本的 sha256 前 16 位，不含行号 —— 无关编辑导致
行号平移不会误报「新 clone」；反之片段内容变了就算新 clone（棘轮口径，偏保守）。

退出码：0 = 通过；1 = 超基线 / 新 clone / 输入损坏（fail-closed）；2 = 用法错误。
"""

from __future__ import annotations

import argparse
import contextlib
import hashlib
import io
import json
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

MAC_PREFIX = "TingFi/Mac/"
DEFAULT_TOLERANCE_PT = 0.10
TOOL = "jscpd@5.4.3"
PARAMS = {"minTokens": 50, "minLines": 5, "pattern": "TingFi/**/*.swift"}
DUP_GATE_PREFIX = "DUP-GATE:"
NL = chr(10)


class GateError(Exception):
    """输入缺失 / 结构不符 / 无法解析 —— 一律 fail-closed。"""


def _norm(path: object) -> str:
    """归一化 clone 里的文件路径：去 ./ 前缀；绝对路径截到 TingFi/ 段。"""
    p = str(path)
    if p.startswith("./"):
        p = p[2:]
    idx = p.find("TingFi/")
    if idx > 0:
        p = p[idx:]
    return p


def classify(clone: dict) -> str:
    """返回 same（同文件）/ twin（平台双胞胎）/ cross（普通跨文件）。"""
    a = _norm((clone.get("firstFile") or {}).get("name", ""))
    b = _norm((clone.get("secondFile") or {}).get("name", ""))
    if not a or not b:
        raise GateError("clone 缺少文件名：%r" % (clone,))
    if a == b:
        return "same"
    if a.startswith(MAC_PREFIX) != b.startswith(MAC_PREFIX):
        return "twin"
    return "cross"


def signature(clone: dict) -> str:
    """clone 内容签名（不含行号），用于「基线里没有的新 clone」比对。"""
    a = _norm((clone.get("firstFile") or {}).get("name", ""))
    b = _norm((clone.get("secondFile") or {}).get("name", ""))
    payload = json.dumps(
        ["|".join(sorted([a, b])), str(clone.get("tokens", "")), str(clone.get("fragment", ""))],
        ensure_ascii=False,
    )
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()[:16]


def _agg(clones: list[dict]) -> dict:
    return {
        "clones": len(clones),
        "lines": sum(int(c.get("lines", 0)) for c in clones),
        "tokens": sum(int(c.get("tokens", 0)) for c in clones),
    }


def _pct(lines: int, total: int) -> float:
    return (lines * 100.0 / total) if total else 0.0


def analyze(report: dict) -> dict:
    """按口径拆分 clone，给出总重复 / 平台双胞胎 / 门禁口径三组数字。"""
    stats = report.get("statistics") or {}
    total_stats = stats.get("total") or {}
    scanned_lines = int(total_stats.get("lines") or 0)
    if scanned_lines <= 0:
        raise GateError("jscpd 报告缺少 statistics.total.lines（是否没扫到任何文件？）")
    dups = report.get("duplicates")
    if not isinstance(dups, list):
        raise GateError("jscpd 报告缺少 duplicates 数组")

    buckets: dict[str, list[dict]] = {"same": [], "twin": [], "cross": []}
    for clone in dups:
        if not isinstance(clone, dict):
            raise GateError("duplicates 条目不是对象：%r" % (clone,))
        buckets[classify(clone)].append(clone)

    all_clones = buckets["same"] + buckets["twin"] + buckets["cross"]
    gated_clones = buckets["same"] + buckets["cross"]
    total = _agg(all_clones)
    gated = _agg(gated_clones)
    total["scannedLines"] = scanned_lines
    total["percentage"] = _pct(total["lines"], scanned_lines)
    gated["percentage"] = _pct(gated["lines"], scanned_lines)

    # 与 jscpd 自己的 statistics 对表：不一致说明报告被改过 / 版本口径变了。
    # 仍按明细算，但把差异说出来（只告警不阻断，避免上游小改版直接红）。
    mismatch = []
    reported_clones = total_stats.get("clones")
    reported_lines = total_stats.get("duplicatedLines")
    if reported_clones not in (None, total["clones"]):
        mismatch.append("clones %d != statistics %s" % (total["clones"], reported_clones))
    if reported_lines not in (None, total["lines"]):
        mismatch.append("lines %d != statistics %s" % (total["lines"], reported_lines))

    counts: dict[str, int] = {}
    examples: dict[str, dict] = {}
    for clone in gated_clones:
        sig = signature(clone)
        counts[sig] = counts.get(sig, 0) + 1
        examples.setdefault(sig, clone)

    return {
        "scannedLines": scanned_lines,
        "total": total,
        "gated": gated,
        "twins": _agg(buckets["twin"]),
        "sameFile": _agg(buckets["same"]),
        "crossFile": _agg(buckets["cross"]),
        "signatureCounts": counts,
        "signatureExamples": examples,
        "mismatch": mismatch,
    }


def baseline_doc(summary: dict, tolerance_pt: float) -> dict:
    return {
        "generatedAt": datetime.now(timezone.utc).replace(microsecond=0).isoformat(),
        "tool": TOOL,
        "params": dict(PARAMS),
        "tolerancePt": tolerance_pt,
        "exclude": "platform twins: exactly one side under TingFi/Mac/ (macOS<->iOS mirrored views)",
        "scannedLines": summary["scannedLines"],
        "total": {
            "clones": summary["total"]["clones"],
            "lines": summary["total"]["lines"],
            "percentage": round(summary["total"]["percentage"], 4),
        },
        "gated": {
            "clones": summary["gated"]["clones"],
            "lines": summary["gated"]["lines"],
            "percentage": round(summary["gated"]["percentage"], 4),
        },
        "excludedTwins": {
            "clones": summary["twins"]["clones"],
            "lines": summary["twins"]["lines"],
        },
        "clones": dict(sorted(summary["signatureCounts"].items())),
    }


def load_json(path: Path) -> dict:
    try:
        with path.open(encoding="utf-8") as fh:
            data = json.load(fh)
    except FileNotFoundError as exc:
        raise GateError("找不到文件：%s" % path) from exc
    except json.JSONDecodeError as exc:
        raise GateError("%s 不是合法 JSON：%s" % (path, exc)) from exc
    if not isinstance(data, dict):
        raise GateError("%s 顶层不是对象" % path)
    return data


def _short(path: str) -> str:
    return path if len(path) <= 70 else "…" + path[-69:]


def _describe(clone: dict) -> str:
    a = _norm((clone.get("firstFile") or {}).get("name", ""))
    b = _norm((clone.get("secondFile") or {}).get("name", ""))
    la = (clone.get("firstFile") or {}).get("start")
    lb = (clone.get("secondFile") or {}).get("start")
    return "%s:%s ↔ %s:%s（%s 行）" % (_short(a), la, _short(b), lb, clone.get("lines", "?"))


def check_enforce(summary: dict, baseline: dict) -> list[str]:
    """返回问题列表；空 = 通过。"""
    base_gated = baseline.get("gated") or {}
    if "percentage" not in base_gated:
        raise GateError("基线缺少 gated.percentage —— 用 --write-baseline 重新生成")
    try:
        tol = float(baseline.get("tolerancePt", DEFAULT_TOLERANCE_PT))
    except (TypeError, ValueError) as exc:
        raise GateError("基线 tolerancePt 非法：%r" % (baseline.get("tolerancePt"),)) from exc
    base_pct = float(base_gated["percentage"])

    problems: list[str] = []
    delta = summary["gated"]["percentage"] - base_pct
    if delta > tol + 1e-9:
        problems.append(
            "门禁口径重复率 %.2f%% 超过基线 %.2f%% + 容差 %.2fpt（实际 +%.2fpt）"
            % (summary["gated"]["percentage"], base_pct, tol, delta)
        )

    base_counts = baseline.get("clones") or {}
    if not isinstance(base_counts, dict):
        raise GateError("基线 clones 字段不是对象")
    new_clones: list[tuple[dict, int]] = []
    for sig, count in summary["signatureCounts"].items():
        before = int(base_counts.get(sig, 0))
        if count > before:
            new_clones.append((summary["signatureExamples"][sig], count - before))
    if new_clones:
        total_new = sum(n for _, n in new_clones)
        problems.append(
            "发现 %d 个基线快照里没有的新 clone（不是行号平移，是片段内容变了 / 新复制）" % total_new
        )
        ordered = sorted(new_clones, key=lambda item: -int(item[0].get("lines", 0)))
        for clone, count in ordered[:8]:
            suffix = " ×%d" % count if count > 1 else ""
            problems.append("  · %s%s" % (_describe(clone), suffix))
        if total_new > 8:
            problems.append("  · …另有 %d 个，见上方完整报告" % (total_new - 8))
    return problems


def render(summary: dict, baseline: dict | None, status: str) -> str:
    t, g, tw = summary["total"], summary["gated"], summary["twins"]
    lines = [
        f"重复代码门禁（{TOOL} · min-tokens {PARAMS['minTokens']} / min-lines {PARAMS['minLines']} · {PARAMS['pattern']}）",
        f"  扫描行数      {summary['scannedLines']:,}",
        f"  总重复        {t['clones']} 块 / {t['lines']:,} 行 / {t['percentage']:.2f}%",
        f"  平台双胞胎    {tw['clones']} 块 / {tw['lines']:,} 行（macOS↔iOS 对称视图，按口径排除）",
        f"  门禁口径      {g['clones']} 块 / {g['lines']:,} 行 / {g['percentage']:.2f}%"
        f"（同文件 {summary['sameFile']['clones']} 块 + 普通跨文件 {summary['crossFile']['clones']} 块）",
    ]
    if baseline:
        lines.append(
            f"  基线          {float(baseline['gated']['percentage']):.2f}% "
            f"± {float(baseline.get('tolerancePt', DEFAULT_TOLERANCE_PT)):.2f}pt"
        )
    if summary["mismatch"]:
        lines.append("  ⚠️ 明细与 jscpd statistics 不一致：" + "；".join(summary["mismatch"]))
    lines.append(
        f"{DUP_GATE_PREFIX} total {t['percentage']:.2f}% ({t['lines']} lines) | "
        f"gated {g['percentage']:.2f}% ({g['lines']} lines) | twins-excluded {tw['lines']} lines | "
        f"same-file {summary['sameFile']['clones']} | cross-file {summary['crossFile']['clones']} | "
        f"status {status}"
    )
    return NL.join(lines)


def _capture(argv: list[str]) -> tuple[int, str]:
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(buf):
        code = main(argv)
    return code, buf.getvalue()


def selftest() -> int:
    """桩数据自测：不依赖 jscpd / 网络，只验证口径与门禁分支。"""
    failures: list[str] = []

    def check(name: str, ok: bool, detail: str = "") -> None:
        extra = ("（%s）" % detail) if detail and not ok else ""
        print(("  ✅ " if ok else "  ❌ ") + name + extra)
        if not ok:
            failures.append(name)

    def clone(a: str, b: str, lines: int = 10, tokens: int = 80, fragment: str = "same()") -> dict:
        return {
            "format": "swift",
            "lines": lines,
            "tokens": tokens,
            "fragment": fragment,
            "firstFile": {"name": a, "start": 10, "end": 10 + lines - 1},
            "secondFile": {"name": b, "start": 50, "end": 50 + lines - 1},
        }

    base = Path(tempfile.mkdtemp(prefix="dup-gate-selftest-"))
    try:
        # 桩数据：扫描 1000 行。同文件 10 行 + 普通跨文件 10 行（计入），
        # Mac→iOS 20 行 + iOS→Mac 5 行（排除，其中一对是反向顺序）。
        report = {
            "statistics": {"total": {"lines": 1000, "clones": 4, "duplicatedLines": 45}},
            "duplicates": [
                clone("TingFi/Views/A.swift", "TingFi/Views/A.swift", 10),
                clone("TingFi/Views/B.swift", "TingFi/Views/C.swift", 10, fragment="cross()"),
                clone("TingFi/Mac/MacD.swift", "TingFi/Views/D.swift", 20, fragment="twin()"),
                clone("TingFi/Views/E.swift", "TingFi/Mac/MacE.swift", 5, fragment="twin2()"),
            ],
        }
        report_path = base / "report.json"
        report_path.write_text(json.dumps(report), encoding="utf-8")

        # 断言 1：平台双胞胎排除、同文件 clone 保留
        code, out = _capture(["--report", str(report_path), "--report-only"])
        check("report-only 正常输入 exit 0", code == 0, "exit=%d" % code)
        check(
            "平台双胞胎被排除（门禁 20 行 = 2.00%，而非 45 行）",
            "gated 2.00% (20 lines)" in out,
            out,
        )
        check("同文件 clone 未被排除（same-file 1）", "same-file 1" in out, out)
        check(
            "反向顺序的 Mac↔iOS 同样识别为双胞胎（twins-excluded 25 行）",
            "twins-excluded 25 lines" in out,
            out,
        )
        check("总重复仍包含双胞胎（total 4.50%）", "total 4.50%" in out, out)

        summary = analyze(report)
        baseline = {
            "tolerancePt": 0.10,
            "gated": {"percentage": 2.0, "lines": 20, "clones": 2},
            "clones": dict(sorted(summary["signatureCounts"].items())),
        }
        base_path = base / "baseline.json"
        base_path.write_text(json.dumps(baseline), encoding="utf-8")
        code, out = _capture(
            ["--report", str(report_path), "--enforce", "--baseline", str(base_path)]
        )
        check("enforce 恰在基线内 exit 0", code == 0, "exit=%d / %s" % (code, out))

        # 断言 2：超基线容差 → exit 1
        over = dict(baseline)
        over["gated"] = {"percentage": 1.5, "lines": 15, "clones": 2}
        over_path = base / "baseline-over.json"
        over_path.write_text(json.dumps(over), encoding="utf-8")
        code, out = _capture(
            ["--report", str(report_path), "--enforce", "--baseline", str(over_path)]
        )
        check("超基线容差 exit 1", code == 1, "exit=%d" % code)
        check("超基线时说明原因", "超过基线" in out, out)

        # 断言 3：基线快照里没有的新 clone → exit 1
        no_clones = dict(baseline)
        no_clones["clones"] = {}
        nc_path = base / "baseline-newclone.json"
        nc_path.write_text(json.dumps(no_clones), encoding="utf-8")
        code, out = _capture(
            ["--report", str(report_path), "--enforce", "--baseline", str(nc_path)]
        )
        check("基线里没有的新 clone exit 1", code == 1, "exit=%d" % code)
        check("新 clone 报告点名位置", "Views/A.swift:10" in out, out)

        # 断言 4：report-only 遇到坏输入也必须 exit 0（观察期不阻塞）
        bad = base / "bad.json"
        bad.write_text("{not json", encoding="utf-8")
        code, out = _capture(["--report", str(bad), "--report-only"])
        check(
            "report-only 坏输入仍 exit 0（只打印原因）",
            code == 0 and "不是合法 JSON" in out,
            "exit=%d / %s" % (code, out),
        )

        # 断言 5：enforce 坏输入 fail-closed
        code, _ = _capture(["--report", str(bad), "--enforce"])
        check("enforce 坏输入 exit 1（fail-closed）", code == 1, "exit=%d" % code)

        # 断言 6：绝对路径也能正确归类（CI 报告可能带绝对路径）
        abs_report = {
            "statistics": {"total": {"lines": 100, "clones": 1, "duplicatedLines": 10}},
            "duplicates": [clone("/build/TingFi/Mac/X.swift", "/build/TingFi/Views/X.swift", 10)],
        }
        abs_path = base / "abs.json"
        abs_path.write_text(json.dumps(abs_report), encoding="utf-8")
        code, out = _capture(["--report", str(abs_path), "--report-only"])
        check("绝对路径的双胞胎同样排除", "gated 0.00% (0 lines)" in out, out)
    finally:
        import shutil

        shutil.rmtree(base, ignore_errors=True)

    if failures:
        print("❌ selftest 失败 %d 项：%s" % (len(failures), "；".join(failures)))
        return 1
    print("✅ selftest 全过（双胞胎排除 / 同文件计入 / 超基线红 / 新 clone 红 / 坏输入分支）")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="重复代码门禁（排除 macOS↔iOS 平台双胞胎）")
    parser.add_argument("--report", help="jscpd --reporters json 产出的 jscpd-report.json")
    parser.add_argument(
        "--baseline",
        default="scripts/dup-baseline.json",
        help="基线文件（默认 scripts/dup-baseline.json）",
    )
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--report-only", action="store_true", help="只报告，永远 exit 0")
    mode.add_argument("--enforce", action="store_true", help="与基线比，超容差 / 新 clone 时 exit 1")
    mode.add_argument("--write-baseline", action="store_true", help="把当前结果写成基线文件")
    mode.add_argument("--selftest", action="store_true", help="桩数据自测（不读真实报告）")
    parser.add_argument(
        "--tolerance",
        type=float,
        default=DEFAULT_TOLERANCE_PT,
        help="基线容差（百分点，默认 %s）" % DEFAULT_TOLERANCE_PT,
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    if args.selftest:
        return selftest()

    report_only = args.report_only or not (args.enforce or args.write_baseline)
    if not args.report:
        print("❌ 缺少 --report <jscpd-report.json>（或用 --selftest）", file=sys.stderr)
        return 0 if report_only else 2

    report_path = Path(args.report)
    baseline_path = Path(args.baseline)
    try:
        summary = analyze(load_json(report_path))
        baseline = None
        problems: list[str] = []
        if args.enforce:
            baseline = load_json(baseline_path)
            problems = check_enforce(summary, baseline)
        elif args.write_baseline:
            baseline_path.parent.mkdir(parents=True, exist_ok=True)
            body = json.dumps(baseline_doc(summary, args.tolerance), ensure_ascii=False, indent=2)
            baseline_path.write_text(body + NL, encoding="utf-8")
            print("✅ 已写入基线：%s" % baseline_path)
        print(render(summary, baseline, "fail" if problems else "ok"))
        for problem in problems:
            print("❌ " + problem)
        return 1 if problems else 0
    except GateError as exc:
        print("❌ 重复代码门禁：%s" % exc)
        if report_only:
            print("%s status error (%s)" % (DUP_GATE_PREFIX, exc))
            return 0
        return 1


if __name__ == "__main__":
    sys.exit(main())
