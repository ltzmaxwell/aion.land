#!/usr/bin/env python3
"""Go-style test runner for Aion's pure zero-GC GnoVM (`packages/gnovm/tests/`).

Usage:
  python3 scripts/gnovm_test.py                     # Run all 4,480 tests in eval/ledger_manifest.json
  python3 scripts/gnovm_test.py zrealm_lend         # Run tests matching 'zrealm_lend'
  python3 scripts/gnovm_test.py -v zrealm_ctw_      # Verbose: show per-file output & timing
  python3 scripts/gnovm_test.py --only-clean v3_    # Run only manifest-Clean tests matching 'v3_'
  python3 scripts/gnovm_test.py --show a1.gno       # Run one file and print full actual vs expected
"""
import argparse
import concurrent.futures
import json
import os
import re
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "eval"))
import ledger as L  # noqa: E402

DEFAULT_RUNNER = os.path.join(ROOT, "bin", "gnovm")


def run_entry(runner: str, ent: dict) -> dict:
    rel = ent["file"]
    corpus = ent.get("corpus", "gnovm")
    t0 = time.perf_counter()
    if corpus == "gocorpus":
        full = os.path.join(L.UPSTREAM_GOCORPUS, rel)
        raw = open(full, "rb").read()
        gmeta = L.parse_gocorpus_file(raw.decode("utf-8", errors="replace"))
        mode = ent.get("mode", gmeta["mode"])
        try:
            if mode == "errorcheck":
                proc = subprocess.run([runner, "--check-only", full], capture_output=True, text=True, timeout=5)
                has_leak = "leak" in proc.stderr
                reported_lines = {int(m.group(1)) for m in re.finditer(r"line (\d+):", proc.stdout + proc.stderr)}
                want_lines = set(gmeta["error_lines"])
                passed = (proc.returncode != 0) and (not has_leak) and (len(want_lines) > 0) and want_lines.issubset(reported_lines)
                expected = f"error lines {sorted(want_lines)}"
                actual = (proc.stdout + proc.stderr).strip()
            elif mode == "compile":
                proc = subprocess.run([runner, "--check-only", full], capture_output=True, text=True, timeout=5)
                has_leak = "leak" in proc.stderr
                passed = (proc.returncode == 0) and (not has_leak)
                expected = "(compile ok)"
                actual = (proc.stdout + proc.stderr).strip()
            else:
                proc = subprocess.run([runner, full], capture_output=True, text=True, timeout=5)
                has_leak = "leak" in proc.stderr
                want_out = gmeta["expected_output"] or ""
                got_out = "\n".join(l.rstrip() for l in proc.stdout.strip().splitlines())
                want_norm = "\n".join(l.rstrip() for l in want_out.strip().splitlines())
                passed = (proc.returncode == 0) and (not has_leak) and (got_out == want_norm)
                expected = want_norm
                actual = got_out if proc.returncode == 0 else (proc.stdout + proc.stderr).strip()
        except subprocess.TimeoutExpired:
            passed, has_leak, expected, actual = False, False, "", "<TIMEOUT>"
        dt_ms = (time.perf_counter() - t0) * 1000.0
        return {
            "file": rel,
            "corpus": corpus,
            "bucket": ent.get("bucket", ""),
            "verdict": ent.get("verdict", ""),
            "passed": passed,
            "leak": has_leak,
            "expected": expected,
            "actual": actual,
            "ms": dt_ms,
        }

    full = os.path.join(L.UPSTREAM_FILES, rel)
    raw = open(full, "rb").read()
    meta = L.parse_filetest(raw.decode("utf-8", errors="replace"))
    try:
        proc = subprocess.run([runner, full], capture_output=True, text=True, timeout=5)
        has_leak = "leak" in proc.stderr
        if meta["expected_error"] is not None:
            want = L.normalize_go_ast_debug(meta["expected_error"].splitlines()[0])
            passed = (proc.returncode != 0) and (not has_leak) and (want in (proc.stdout + proc.stderr))
            expected = f"ERROR containing: {want}"
            actual = (proc.stdout + proc.stderr).strip()
        elif meta["expected_output"] is not None:
            want_lines = L.normalize_output_block(meta["expected_output"])
            got_lines = L.normalize_output_block(proc.stdout)
            passed = (proc.returncode == 0) and (not has_leak) and (got_lines == want_lines)
            expected = want_lines
            actual = got_lines if proc.returncode == 0 else (proc.stdout + proc.stderr).strip()
        else:
            passed = (proc.returncode == 0) and (not has_leak)
            expected = "(exit 0)"
            actual = (proc.stdout + proc.stderr).strip()
    except subprocess.TimeoutExpired:
        passed, has_leak, expected, actual = False, False, "", "<TIMEOUT>"
    dt_ms = (time.perf_counter() - t0) * 1000.0
    return {
        "file": rel,
        "corpus": corpus,
        "bucket": ent.get("bucket", ""),
        "verdict": ent.get("verdict", ""),
        "passed": passed,
        "leak": has_leak,
        "expected": expected,
        "actual": actual,
        "ms": dt_ms,
    }


def main() -> int:
    ap = argparse.ArgumentParser(description="Run GnoVM filetests from packages/gnovm/tests/")
    ap.add_argument("pattern", nargs="?", default="", help="Substring filter (matches file name or bucket)")
    ap.add_argument("-v", "--verbose", action="store_true", help="Print each test result")
    ap.add_argument("--show", action="store_true", help="Show actual vs expected output for every matched test")
    ap.add_argument("--only-clean", action="store_true", help="Only run tests whose manifest verdict is Clean")
    ap.add_argument("--runner", default=DEFAULT_RUNNER, help="Path to gnovm runner binary (default: ./bin/gnovm)")
    ap.add_argument("--jobs", type=int, default=8, help="Parallel worker threads")
    args = ap.parse_args()

    if not os.path.exists(args.runner):
        print(f"error: {args.runner} not found — run `make gnovm` first", file=sys.stderr)
        return 2

    manifest = json.load(open(L.MANIFEST_PATH))
    entries = manifest.get("entries", [])
    if args.only_clean:
        entries = [e for e in entries if e.get("verdict") == "Clean"]
    if args.pattern:
        pat = args.pattern.lower()
        entries = [
            e for e in entries
            if pat in e["file"].lower() or pat in e.get("bucket", "").lower() or pat in e.get("corpus", "").lower()
        ]

    if not entries:
        print(f"no tests matched pattern {args.pattern!r}")
        return 1

    # Warm up binary once
    subprocess.run([args.runner, "--help"], capture_output=True, text=True, timeout=10)

    t0 = time.perf_counter()
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        results = list(pool.map(lambda e: run_entry(args.runner, e), entries))
    elapsed = time.perf_counter() - t0

    passed_cnt = sum(1 for r in results if r["passed"])
    leaks = sum(1 for r in results if r["leak"])
    clean_regressions = [r for r in results if r["verdict"] == "Clean" and not r["passed"]]

    by_bucket = {}
    for r in results:
        b = r["bucket"] or r["corpus"]
        c, n = by_bucket.get(b, (0, 0))
        by_bucket[b] = (c + (1 if r["passed"] else 0), n + 1)

    if args.verbose or args.show or len(results) <= 25:
        for r in results:
            tag = "PASS" if r["passed"] else ("REGRESS" if r["verdict"] == "Clean" else "KNOWN_ISSUE")
            leak_s = " [LEAK!]" if r["leak"] else ""
            print(f"--- {tag:<11} {r['file']} ({r['ms']:.1f}ms){leak_s}")
            if args.show or tag == "REGRESS":
                print(f"    expected: {r['expected'][:300]!r}")
                print(f"    actual:   {r['actual'][:300]!r}")

    print()
    print(f"GnoVM Tests ({L.UPSTREAM_FILES}):")
    for b, (c, n) in sorted(by_bucket.items()):
        pct = 100.0 * c / n if n else 0.0
        print(f"  {b:<28} {c:>4}/{n:<4} ({pct:5.1f}%)")
    pct_all = 100.0 * passed_cnt / len(results)
    print(f"TOTAL: {passed_cnt}/{len(results)} Clean ({pct_all:.1f}%), leaks={leaks}, regressions={len(clean_regressions)} in {elapsed:.2f}s")
    return 1 if (leaks > 0 or clean_regressions) else 0


if __name__ == "__main__":
    raise SystemExit(main())
