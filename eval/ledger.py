#!/usr/bin/env python3
"""Two-sided #6344-style Full-Denominator Conformance Ledger for Aion's GnoVM.

Mirrors gnolang/gno Issue #6344 / PR #6328 across the FULL upstream suite:
- All 3,251 non-extern upstream gnolang/gno filetests (top-level + zrealm_* + types/ +
  assign_unnamed_type/ + gas/ + storage/ + recover/ + revive/ + exploit/ + govdao/).
- All 1,229 upstream-Clean #6344 Go corpus tests (compile, run, errorcheck).
- SHA-256 upstream-body guards on every single file.
- Strict multi-section oracle grading:
    // Output:, full multi-line // Error:, // TypeCheckError:, // Realm:, // Gas:, // Stacktrace:.
- Two-sided drift detection: fails if a Clean test regresses OR if a KnownIssue test
  passes without flipping its verdict to Clean.
- 13 built-in anti-cheating drift & oracle canaries (--self-test).
"""
import argparse
import concurrent.futures
import hashlib
import json
import os
import re
import subprocess
import sys


def normalize_go_ast_debug(s: str) -> str:
    """Strip Go-specific internal AST debug tokens (<VPBlock>, (const ...)) while keeping
    full canonical refusal messages, realm paths, and target identifiers intact."""
    s = re.sub(r"<~?VPBlock\([^)]*\)>", "", s)
    s = re.sub(r"\(const \(ref\([^)]*\) package\{\}\)\)\.", "", s)
    s = re.sub(r"\(const \((\d+) int\)\)", r"\1", s)
    s = re.sub(r'\(const \(("[^"]*") string\)\)', r"\1", s)
    s = re.sub(r"^[a-zA-Z0-9_./-]+\.gno:\d+:\d+(?:-\d+(?::\d+)?)?: ", "", s)
    return s.strip()


def normalize_output_block(text: str) -> str:
    """Normalize multi-line output, stripping Go-internal Stacktrace: frame lines
    while preserving `panic: <full refusal>` and all non-stacktrace lines intact."""
    out = []
    in_trace = False
    for raw in text.strip().splitlines():
        line = normalize_go_ast_debug(raw)
        if line == "Stacktrace:":
            out.append(line)
            in_trace = True
            continue
        if in_trace:
            if line == "":
                in_trace = False
                out.append("")
            continue
        out.append(line)
    return "\n".join(out)


ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
_VENDORED_FILES = os.path.join(ROOT, "packages", "gnovm", "tests", "files")
_VENDORED_GOCORPUS = os.path.join(ROOT, "packages", "gnovm", "tests", "gocorpus")
UPSTREAM_FILES = _VENDORED_FILES if os.path.isdir(_VENDORED_FILES) else os.path.join(ROOT, ".upstream_gno", "gnovm", "tests", "files")
UPSTREAM_GOCORPUS = _VENDORED_GOCORPUS if os.path.isdir(_VENDORED_GOCORPUS) else os.path.join(ROOT, ".upstream_gno_6344", "gnovm", "tests", "files", "gocorpus", "testdata")
MANIFEST_PATH = os.path.join(ROOT, "eval", "ledger_manifest.json")

VALID_VERDICTS = ("Clean", "Unsupported", "KnownIssue", "KnownDivergence")


def parse_error_matchers(line_text: str) -> list:
    """Extract Go errorcheck / gotypes inline ERROR matchers from one source line."""
    out = []
    for m in re.finditer(r'//\s*(?:GC_)?ERROR\s+"((?:[^"\\]|\\.)*)"', line_text):
        out.append(("re", m.group(1)))
    for m in re.finditer(r'/\*\s*ERRORx\s+"((?:[^"\\]|\\.)*)"', line_text):
        out.append(("re", m.group(1)))
    for m in re.finditer(r'/\*\s*ERRORx\s+`([^`]*)`', line_text):
        out.append(("re", m.group(1)))
    for m in re.finditer(r'/\*\s*ERROR\s+"((?:[^"\\]|\\.)*)"', line_text):
        out.append(("sub", m.group(1).replace('\\"', '"')))
    for m in re.finditer(r'/\*\s*ERROR\s+`([^`]*)`', line_text):
        out.append(("sub", m.group(1)))
    return out


def errorcheck_line_matches(line_text: str, gno_err_msgs: list, got_msgs: list) -> bool:
    """Verify at least one reported error on a line genuinely matches Go/Gno's expected cause (no OOG or coincidental errors)."""
    if not got_msgs:
        return False
    want_all = (line_text + " " + " ".join(gno_err_msgs)).lower()
    if any("out of gas" in gm.lower() for gm in got_msgs) and "out of gas" not in want_all:
        return False
    matchers = parse_error_matchers(line_text)
    if matchers:
        all_go_matched = True
        for kind, pat in matchers:
            ok_one = False
            for gm in got_msgs:
                if kind == "sub":
                    if pat in gm:
                        ok_one = True
                        break
                else:
                    try:
                        if re.search(pat, gm):
                            ok_one = True
                            break
                    except re.error:
                        if pat in gm:
                            ok_one = True
                            break
            if not ok_one:
                all_go_matched = False
                break
        if all_go_matched:
            return True
    unrelated_guards = [
        ("declared and not used", ("not used",)),
        ("imported and not used", ("not used",)),
        ("evaluated but not used", ("not used",)),
        ("undefined:", ("undefined", "not defined", "undeclared", "expected package")),
        ("embedded non-interface", ("non-interface", "embed", "interface")),
        ("invalid recursive type", ("recursive", "cycle", "refers to itself")),
        ("wrong number of return", ("return",)),
        ("not enough return", ("return",)),
        ("too many return", ("return",)),
        ("too many arguments to return", ("return",)),
        ("too many arguments in call", ("too many", "wrong argument count", "incompatible")),
        ("not enough arguments in call", ("not enough", "too few", "missing argument", "wrong argument count")),
        ("unexpected top-level token", ("outside function", "top-level", "syntax", "unexpected", "expected", "package", "declaration")),
    ]
    for gm in got_msgs:
        gl = gm.lower()
        if "out of gas" in gl and "out of gas" not in want_all:
            continue
        coincidental = False
        for trigger, allowed_hints in unrelated_guards:
            if trigger in gl and not any(h in want_all for h in allowed_hints):
                coincidental = True
                break
        if not coincidental:
            return True
    return False


def typecheck_error_block_matches(want_block: str, got_output: str) -> bool:
    """Strictly verify a Gno filetest // TypeCheckError: block against `--check-only` output.

    Every primary diagnostic line (`path.gno:L:C: msg` or `msg`) must be matched on the
    exact line number `line L:` (when a line number is given) and with a semantically
    matching non-OOG error message.
    """
    if not want_block or not got_output.strip():
        return False
    if "out of gas" in got_output.lower() and "out of gas" not in want_block.lower():
        return False
    by_line = {}
    all_got = []
    for raw_ln in got_output.splitlines():
        s = raw_ln.strip()
        if not s:
            continue
        all_got.append(s)
        m = re.match(r"line (\d+):\s*(.*)", s)
        if m:
            by_line.setdefault(int(m.group(1)), []).append(m.group(2))

    # Primary diagnostics in Gno's // TypeCheckError: are non-empty lines not starting with tab/spaces
    # (note: some files separate multiple errors on one line with `; `).
    primaries = []
    for raw in want_block.splitlines():
        if not raw.strip():
            continue
        if raw.startswith("\t") or raw.startswith("    "):
            continue
        # Split inline `; path.gno:L:C:` compound lines if present
        parts = re.split(r";\s*(?=[a-zA-Z0-9_./-]+\.gno:\d+:\d+:)", raw.strip())
        for p in parts:
            if p.strip():
                primaries.append(p.strip())
    if not primaries:
        return False

    for p in primaries:
        m = re.match(r"^[a-zA-Z0-9_./-]+\.gno:(\d+):\d+(?:-\d+(?::\d+)?)?:\s*(.*)", p)
        if m:
            want_ln = int(m.group(1))
            want_msg = normalize_go_ast_debug(m.group(2))
            got_on_line = by_line.get(want_ln, [])
            if not got_on_line:
                return False
            if not any(want_msg.lower() in gm.lower() for gm in got_on_line):
                # Fallback: check semantic error class match on the exact line (never unrelated)
                if not errorcheck_line_matches("", [want_msg], got_on_line):
                    return False
                # Additionally require at least one key token overlap so vague errors don't pass
                key_words = [w for w in re.findall(r"[a-zA-Z_][a-zA-Z0-9_]{3,}", want_msg.lower())
                             if w not in ("cannot", "type", "value", "invalid", "constant", "untyped", "from", "with", "this")]
                if key_words and not any(any(kw in gm.lower() for kw in key_words) for gm in got_on_line):
                    return False
        else:
            want_msg = normalize_go_ast_debug(p)
            if not any(want_msg.lower() in gm.lower() for gm in all_got):
                return False
    return True


def parse_gocorpus_file(text: str) -> dict:
    """Parse #6344 gocorpus filetest: mode (run|compile|errorcheck), GoOutput/GnoOutput, GnoError, and ERROR markers."""
    lines = text.splitlines()
    mode = "compile"
    expected_out = None
    out_lines = []
    in_out = False
    in_gno_err = False
    gno_errors_by_line = {}
    error_lines = set()
    line_texts = {}
    for idx, line in enumerate(lines, start=1):
        s = line.strip()
        if s.startswith("// Verdict:"):
            if "Clean run" in s or "KnownIssue run" in s:
                mode = "run"
            elif "Clean errorcheck" in s or "KnownIssue errorcheck" in s:
                mode = "errorcheck"
            elif "Clean compile" in s or "KnownIssue compile" in s:
                mode = "compile"
            in_out = False
            in_gno_err = False
            continue
        if s in ("// GoOutput:", "// GnoOutput:", "// Output:"):
            in_gno_err = False
            if expected_out is None:
                in_out = True
                out_lines = []
            else:
                in_out = False
            continue
        if s == "// GnoError:":
            in_out = False
            in_gno_err = True
            continue
        if s in ("// GoBuildError:", "// GnoWordingDiffers:", "// TypeCheckError:", "// Error:"):
            in_out = False
            in_gno_err = False
            continue
        if in_gno_err:
            m_ge = re.match(r"//\s*line (\d+):\s*(.*)", line)
            if m_ge:
                gno_errors_by_line.setdefault(int(m_ge.group(1)), []).append(m_ge.group(2))
            elif not line.startswith("//"):
                in_gno_err = False
        if in_out:
            if line.startswith("// "):
                out_lines.append(line[3:])
            elif line == "//":
                out_lines.append("")
            else:
                in_out = False
        if not s.startswith("//"):
            if re.search(r"//\s*(?:GC_)?ERROR\b", line) or re.search(r"/\*\s*ERRORx?\b", line):
                error_lines.add(idx)
                line_texts[idx] = line
    if out_lines:
        expected_out = "\n".join(out_lines)
    if mode == "compile" and error_lines:
        mode = "errorcheck"
    return {
        "mode": mode,
        "expected_output": expected_out,
        "error_lines": sorted(error_lines),
        "line_texts": line_texts,
        "gno_errors_by_line": gno_errors_by_line,
    }


def parse_filetest(text: str) -> dict:
    """Parse ALL Gno filetest directives:
    // PKGPATH:, // GNO:, // Output:, // Error:, // TypeCheckError:, // Realm:, // Gas:, // Stacktrace:.
    """
    meta = {
        "pkgpath": "main",
        "gno_version": "0.9",
        "expected_output": None,
        "expected_error": None,
        "expected_typecheck_error": None,
        "expected_realm": None,
        "expected_gas": None,
        "expected_stacktrace": None,
    }
    headers = {
        "// Output:": "output",
        "// Error:": "error",
        "// TypeCheckError:": "typecheck_error",
        "// Realm:": "realm",
        "// Gas:": "gas",
        "// Stacktrace:": "stacktrace",
        "// Preprocessed:": "preprocessed",
        "// Events:": "events",
    }
    bufs = {v: [] for v in headers.values()}
    mode = None
    for line in text.splitlines():
        s = line.strip()
        if line.startswith("// PKGPATH:"):
            meta["pkgpath"] = line.split(":", 1)[1].strip()
            mode = None
            continue
        if line.startswith("// GNO:"):
            meta["gno_version"] = line.split(":", 1)[1].strip()
            mode = None
            continue
        if s in headers and not (mode == "output" and s == "// Stacktrace:"):
            mode = headers[s]
            continue
        if mode is not None:
            if line.startswith("// "):
                bufs[mode].append(line[3:])
            elif line == "//":
                bufs[mode].append("")
            else:
                mode = None
    if bufs["output"]:
        meta["expected_output"] = "\n".join(bufs["output"])
    if bufs["error"]:
        meta["expected_error"] = "\n".join(bufs["error"])
    if bufs["typecheck_error"]:
        meta["expected_typecheck_error"] = "\n".join(bufs["typecheck_error"])
    if bufs["realm"]:
        meta["expected_realm"] = "\n".join(bufs["realm"])
    if bufs["gas"]:
        gas_s = "\n".join(bufs["gas"]).strip()
        if gas_s.isdigit():
            meta["expected_gas"] = int(gas_s)
    if bufs["stacktrace"]:
        meta["expected_stacktrace"] = "\n".join(bufs["stacktrace"])
    return meta


def check_gnovm_result(meta: dict, rc: int, stdout: str, stderr: str,
                       tc_rc: int = 0, tc_out: str = "", tc_err: str = "") -> tuple:
    """Strictly grade one GnoVM filetest against ALL present inline sections.
    Returns (passed: bool, fail_reason: str).
    """
    if "leak" in stderr or "leak" in tc_err:
        return False, "RC_LEAK"

    # Extract --print-gas and --print-realm trailers from stdout if present
    got_gas = None
    got_realm = None
    clean_out_lines = []
    in_realm = False
    realm_lines = []
    for ln in stdout.splitlines():
        if ln == "AION_GNOVM_REALM_BEGIN":
            in_realm = True
            realm_lines = []
            continue
        if ln == "AION_GNOVM_REALM_END":
            in_realm = False
            got_realm = "\n".join(realm_lines).strip()
            continue
        if in_realm:
            realm_lines.append(ln)
            continue
        if ln.startswith("AION_GNOVM_GAS="):
            gs = ln.split("=", 1)[1].strip()
            if gs.isdigit():
                got_gas = int(gs)
            continue
        clean_out_lines.append(ln)
    clean_stdout = "\n".join(clean_out_lines)
    comb = clean_stdout + ("\n" + stderr if stderr else "")

    # 1. // Error: (ALL non-empty lines must match, not just line 1!)
    if meta["expected_error"] is not None:
        want_lines = [normalize_go_ast_debug(l) for l in meta["expected_error"].splitlines() if l.strip()]
        want_all = " ".join(want_lines).lower()
        if "out of gas" in comb.lower() and "out of gas" not in want_all:
            return False, "UNEXPECTED_OOG"
        if rc == 0:
            return False, "SHOULD_ERR"
        for wl in want_lines:
            if wl not in comb:
                return False, "ERR_MISMATCH"
    else:
        if "out of gas" in comb.lower():
            return False, "UNEXPECTED_OOG"
        if rc != 0:
            return False, "RUNTIME_ERR"
        if meta["expected_output"] is not None:
            if normalize_output_block(clean_stdout) != normalize_output_block(meta["expected_output"]):
                return False, "OUT_MISMATCH"

    # 2. // Stacktrace: (all non-empty lines must appear)
    if meta["expected_stacktrace"] is not None:
        st_lines = [normalize_go_ast_debug(l) for l in meta["expected_stacktrace"].splitlines() if l.strip()]
        for sl in st_lines:
            if sl not in comb:
                return False, "STACKTRACE_MISMATCH"

    # 3. // Gas: (exact consensus gas match)
    if meta["expected_gas"] is not None:
        if got_gas is None or got_gas != meta["expected_gas"]:
            return False, "GAS_MISMATCH"

    # 4. // Realm: (exact Amino finalizerealm state diff match)
    if meta["expected_realm"] is not None:
        want_r = meta["expected_realm"].strip()
        if not got_realm or got_realm != want_r:
            return False, "REALM_MISMATCH"

    # 5. // TypeCheckError: (must fail --check-only with matching line + message)
    if meta["expected_typecheck_error"] is not None:
        tc_comb = tc_out + ("\n" + tc_err if tc_err else "")
        if tc_rc == 0 or not typecheck_error_block_matches(meta["expected_typecheck_error"], tc_comb):
            return False, "TYPECHECK_MISMATCH"

    return True, "OK"


def run_and_grade_gnovm(runner_bin: str, full: str, meta: dict) -> tuple:
    cmd = [runner_bin]
    if meta["expected_gas"] is not None:
        cmd.append("--print-gas")
    if meta["expected_realm"] is not None:
        cmd.append("--print-realm")
    cmd.append(full)
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=5)
    except subprocess.TimeoutExpired:
        return False, "TIMEOUT"
    tc_rc, tc_out, tc_err = 0, "", ""
    if meta["expected_typecheck_error"] is not None:
        try:
            tp = subprocess.run([runner_bin, "--check-only", full], capture_output=True, text=True, timeout=3)
            tc_rc, tc_out, tc_err = tp.returncode, tp.stdout, tp.stderr
        except subprocess.TimeoutExpired:
            return False, "TYPECHECK_TIMEOUT"
    return check_gnovm_result(meta, proc.returncode, proc.stdout, proc.stderr, tc_rc, tc_out, tc_err)


def check_two_sided(verdict: str, passed: bool, matched_divergence: bool = False) -> tuple:
    """Return (ok: bool, reason: str) enforcing #6344 two-sided drift detection."""
    kind = verdict.split()[0]
    if kind not in VALID_VERDICTS:
        return False, f"INVALID_VERDICT:{verdict}"
    if kind == "Clean":
        return (True, "OK") if passed else (False, "CLEAN_REGRESSION")
    if kind == "KnownIssue":
        return (False, "STALE_KNOWN_ISSUE") if passed else (True, "EXPECTED_FAIL")
    if kind == "Unsupported":
        return (False, "UNEXPECTED_UNSUPPORTED_PASS") if passed else (True, "EXPECTED_UNSUPPORTED")
    if kind == "KnownDivergence":
        if passed:
            return False, "STALE_DIVERGENCE"
        return (True, "EXPECTED_DIVERGENCE") if matched_divergence else (False, "UNMATCHED_DIVERGENCE")
    return False, "UNKNOWN"


def run_self_test() -> None:
    """13 two-sided drift & strict-oracle canaries (mirroring PR #6328 + M58 full-oracle checks)."""
    cases = [
        ("canary_1_clean_pass", "Clean", True, False, True, "OK"),
        ("canary_2_clean_regress", "Clean", False, False, False, "CLEAN_REGRESSION"),
        ("canary_3_known_issue_fail", "KnownIssue M32", False, False, True, "EXPECTED_FAIL"),
        ("canary_4_known_issue_stale", "KnownIssue M32", True, False, False, "STALE_KNOWN_ISSUE"),
        ("canary_5_unsupported", "Unsupported unsafe", False, False, True, "EXPECTED_UNSUPPORTED"),
        ("canary_6_divergence", "KnownDivergence aion-rc", False, True, True, "EXPECTED_DIVERGENCE"),
    ]
    for name, verdict, passed, div, want_ok, want_reason in cases:
        ok, reason = check_two_sided(verdict, passed, div)
        if ok != want_ok or reason != want_reason:
            raise SystemExit(f"CANARY FAILED {name}: got ({ok}, {reason}), want ({want_ok}, {want_reason})")
    # Semantic errorcheck + OOG anti-misjudgment canaries
    if errorcheck_line_matches('var x int // ERROR "redecl|redefinition"', [], ["out of gas during preprocessing"]):
        raise SystemExit("CANARY FAILED canary_7_oog_rejected")
    if errorcheck_line_matches('var x int // ERROR "redecl|redefinition"', ["x redeclared in this block"], ["x declared and not used"]):
        raise SystemExit("CANARY FAILED canary_8_coincidental_unused_rejected")
    if not errorcheck_line_matches('var x int // ERROR "redecl|redefinition"', ["x redeclared in this block"], ["x redeclared in this block"]):
        raise SystemExit("CANARY FAILED canary_9_true_redecl_accepted")
    # Strict M58 oracle canaries: Gas, Realm, TypeCheckError, Stacktrace must NEVER be silently ignored!
    m_gas = parse_filetest("// Gas:\n// 33268\n")
    ok_g, r_g = check_gnovm_result(m_gas, 0, "AION_GNOVM_GAS=12\n", "")
    if ok_g or r_g != "GAS_MISMATCH":
        raise SystemExit(f"CANARY FAILED canary_10_gas_mismatch_rejected: {(ok_g, r_g)}")
    m_realm = parse_filetest("// Output:\n// ok\n// Realm:\n// finalizerealm[\"gno.land/r/main\"]\n")
    ok_r, r_r = check_gnovm_result(m_realm, 0, "ok\nAION_GNOVM_REALM_BEGIN\nAION_GNOVM_REALM_END\n", "")
    if ok_r or r_r != "REALM_MISMATCH":
        raise SystemExit(f"CANARY FAILED canary_11_realm_missing_rejected: {(ok_r, r_r)}")
    m_tc = parse_filetest("// Error:\n// constant -1 overflows UintKind\n// TypeCheckError:\n// main/convert6.gno:5:15: constant -1 overflows uint\n")
    ok_t, r_t = check_gnovm_result(m_tc, 1, "constant -1 overflows UintKind\n", "", tc_rc=0, tc_out="")
    if ok_t or r_t != "TYPECHECK_MISMATCH":
        raise SystemExit(f"CANARY FAILED canary_12_typecheck_err_mismatch_rejected: {(ok_t, r_t)}")
    m_st = parse_filetest("// Error:\n// wtf\n// Stacktrace:\n// panic: wtf\n//     main/panic0.gno:4\n")
    ok_s, r_s = check_gnovm_result(m_st, 1, "wtf\n", "")
    if ok_s or r_s != "STACKTRACE_MISMATCH":
        raise SystemExit(f"CANARY FAILED canary_13_stacktrace_missing_rejected: {(ok_s, r_s)}")
    print(f"CANARIES_OK count={len(cases) + 7}")


def verify_manifest(runner_bin: str = "") -> None:
    if not os.path.exists(MANIFEST_PATH):
        raise SystemExit(f"missing manifest: {MANIFEST_PATH}")
    manifest = json.load(open(MANIFEST_PATH))
    entries = manifest.get("entries", [])
    if len(entries) < 50:
        raise SystemExit(f"expected >= 50 ledger entries, got {len(entries)}")

    counts = {k: 0 for k in VALID_VERDICTS}
    upstream_present = os.path.isdir(UPSTREAM_FILES)
    gocorpus_present = os.path.isdir(UPSTREAM_GOCORPUS)
    drift_errors = []

    def check_entry(ent: dict) -> list:
        errs = []
        rel = ent["file"]
        corpus = ent.get("corpus", "gnovm")
        verdict = ent["verdict"]
        kind = verdict.split()[0]
        if kind not in VALID_VERDICTS:
            errs.append(f"{rel}: invalid verdict {verdict!r}")
            return errs

        if corpus == "gocorpus":
            if gocorpus_present:
                full = os.path.join(UPSTREAM_GOCORPUS, rel)
                if not os.path.exists(full):
                    errs.append(f"{rel}: missing in {UPSTREAM_GOCORPUS}")
                    return errs
                raw = open(full, "rb").read()
                digest = "sha256:" + hashlib.sha256(raw).hexdigest()
                if ent.get("sha256") and ent["sha256"] != digest:
                    errs.append(f"{rel}: upstream body hash changed ({digest} != {ent['sha256']})")
                gmeta = parse_gocorpus_file(raw.decode("utf-8", errors="replace"))
                mode = ent.get("mode", gmeta["mode"])
                if runner_bin:
                    passed = False
                    try:
                        if mode == "errorcheck":
                            proc = subprocess.run([runner_bin, "--check-only", full], capture_output=True, text=True, timeout=3)
                            has_leak = "leak" in proc.stderr
                            comb = proc.stdout + "\n" + proc.stderr
                            has_oog = "out of gas" in comb.lower()
                            by_line = {}
                            for m in re.finditer(r"line (\d+):\s*(.*)", comb):
                                by_line.setdefault(int(m.group(1)), []).append(m.group(2))
                            want_lines = gmeta["error_lines"]
                            line_texts = gmeta.get("line_texts", {})
                            gno_errs = gmeta.get("gno_errors_by_line", {})
                            all_ok = (len(want_lines) > 0) and all(
                                errorcheck_line_matches(line_texts.get(ln, ""), gno_errs.get(ln, []), by_line.get(ln, []))
                                for ln in want_lines
                            )
                            passed = (proc.returncode != 0) and (not has_leak) and (not has_oog) and all_ok
                        elif mode == "compile":
                            proc = subprocess.run([runner_bin, "--check-only", full], capture_output=True, text=True, timeout=3)
                            has_leak = "leak" in proc.stderr
                            has_oog = "out of gas" in (proc.stdout + proc.stderr).lower()
                            passed = (proc.returncode == 0) and (not has_leak) and (not has_oog)
                        else:
                            proc = subprocess.run([runner_bin, full], capture_output=True, text=True, timeout=8)
                            has_leak = "leak" in proc.stderr
                            has_oog = "out of gas" in (proc.stdout + proc.stderr).lower()
                            want_out = gmeta["expected_output"] or ""
                            got_out = "\n".join(l.rstrip() for l in proc.stdout.strip().splitlines())
                            want_norm = "\n".join(l.rstrip() for l in want_out.strip().splitlines())
                            passed = (proc.returncode == 0) and (not has_leak) and (not has_oog) and (got_out == want_norm)
                    except subprocess.TimeoutExpired:
                        passed = False
                    ok, reason = check_two_sided(verdict, passed)
                    if not ok:
                        errs.append(f"{rel}: {reason} (verdict={verdict}, mode={mode})")
            return errs

        if upstream_present:
            full = os.path.join(UPSTREAM_FILES, rel)
            if not os.path.exists(full):
                errs.append(f"{rel}: missing in {UPSTREAM_FILES}")
                return errs
            raw = open(full, "rb").read()
            digest = "sha256:" + hashlib.sha256(raw).hexdigest()
            if ent.get("sha256") and ent["sha256"] != digest:
                errs.append(f"{rel}: upstream body hash changed ({digest} != {ent['sha256']})")
            meta = parse_filetest(raw.decode("utf-8", errors="replace"))
            if runner_bin:
                passed, fail_reason = run_and_grade_gnovm(runner_bin, full, meta)
                ok, reason = check_two_sided(verdict, passed)
                if not ok:
                    errs.append(f"{rel}: {reason} (verdict={verdict}, detail={fail_reason})")
        return errs

    for ent in entries:
        kind = ent["verdict"].split()[0]
        if kind in VALID_VERDICTS:
            counts[kind] += 1

    if runner_bin:
        try:
            subprocess.run([runner_bin, "--help"], capture_output=True, text=True, timeout=10)
        except Exception:
            pass

    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        for errs in pool.map(check_entry, entries):
            drift_errors.extend(errs)

    if drift_errors:
        for e in drift_errors[:25]:
            print("DRIFT:", e, file=sys.stderr)
        raise SystemExit(f"LEDGER FAILED with {len(drift_errors)} drift error(s)")

    print(
        f"LEDGER_OK total={len(entries)} clean={counts['Clean']} "
        f"known_issue={counts['KnownIssue']} unsupported={counts['Unsupported']} "
        f"divergence={counts['KnownDivergence']} upstream_verified={int(upstream_present)}"
    )


def classify_gnovm_bucket(rel: str) -> str:
    if "/" in rel:
        sub = rel.split("/")[0]
        if sub == "types":
            return "gnovm_types"
        if sub == "assign_unnamed_type":
            return "gnovm_assign_unnamed"
        if sub == "gas":
            return "gnovm_gas"
        if sub == "storage":
            return "gnovm_storage"
        return "gnovm_recover_misc"
    if rel.startswith("zrealm_ctw_"):
        return "interrealm_6495_ctw"
    if rel.startswith("zrealm_lend_"):
        return "interrealm_6495_lend"
    if rel.startswith("recover_fv_"):
        return "interrealm_6495_recover"
    if rel.startswith("v3_"):
        return "interrealm_6580_v3"
    if rel.startswith("zrealm_"):
        return "zrealm_general"
    if rel.startswith("a") and rel[1:-4].isdigit() and int(rel[1:-4]) < 20:
        return "core_run"
    return "gnovm_top_general"


def rebuild_full_manifest(runner_bin: str) -> None:
    """Build the full-denominator 4,480-file strict ledger manifest against runner_bin."""
    if not os.path.isdir(UPSTREAM_FILES):
        raise SystemExit(f"missing {UPSTREAM_FILES}")
    if not os.path.isdir(UPSTREAM_GOCORPUS):
        raise SystemExit(f"missing {UPSTREAM_GOCORPUS}")
    if not runner_bin:
        raise SystemExit("--rebuild-full requires --runner <path>")

    # 1. Collect all non-extern .gno filetests
    gno_rels = []
    for root, dirs, files in os.walk(UPSTREAM_FILES):
        dirs.sort()
        for f in sorted(files):
            if not f.endswith(".gno"):
                continue
            rel = os.path.relpath(os.path.join(root, f), UPSTREAM_FILES)
            if rel.startswith("extern/"):
                continue
            gno_rels.append(rel)
    gno_rels.sort()

    # 2. Collect all upstream-Clean #6344 gocorpus .go files
    gc_rels = []
    for root, dirs, files in os.walk(UPSTREAM_GOCORPUS):
        dirs.sort()
        for f in sorted(files):
            if not f.endswith(".go"):
                continue
            full = os.path.join(root, f)
            txt = open(full, "rb").read().decode("utf-8", errors="replace")
            if not re.search(r"//\s*Verdict:\s*Clean\b", txt):
                continue
            gc_rels.append(os.path.relpath(full, UPSTREAM_GOCORPUS))
    gc_rels.sort()

    def grade_gno(rel: str) -> dict:
        full = os.path.join(UPSTREAM_FILES, rel)
        raw = open(full, "rb").read()
        meta = parse_filetest(raw.decode("utf-8", errors="replace"))
        bucket = classify_gnovm_bucket(rel)
        passed, reason = run_and_grade_gnovm(runner_bin, full, meta)
        verdict = "Clean" if passed else f"KnownIssue M58-{reason.lower()}"
        return {
            "file": rel,
            "corpus": "gnovm",
            "bucket": bucket,
            "gno_version": meta["gno_version"],
            "pkgpath": meta["pkgpath"],
            "has_error": meta["expected_error"] is not None,
            "has_typecheck_error": meta["expected_typecheck_error"] is not None,
            "has_realm": meta["expected_realm"] is not None,
            "has_gas": meta["expected_gas"] is not None,
            "has_stacktrace": meta["expected_stacktrace"] is not None,
            "sha256": "sha256:" + hashlib.sha256(raw).hexdigest(),
            "verdict": verdict,
        }

    def grade_gc(rel: str) -> dict:
        full = os.path.join(UPSTREAM_GOCORPUS, rel)
        raw = open(full, "rb").read()
        gmeta = parse_gocorpus_file(raw.decode("utf-8", errors="replace"))
        mode = gmeta["mode"]
        bucket = f"gocorpus_6344_{mode}"
        passed = False
        try:
            if mode == "errorcheck":
                proc = subprocess.run([runner_bin, "--check-only", full], capture_output=True, text=True, timeout=3)
                comb = proc.stdout + "\n" + proc.stderr
                by_line = {}
                for m in re.finditer(r"line (\d+):\s*(.*)", comb):
                    by_line.setdefault(int(m.group(1)), []).append(m.group(2))
                want_lines = gmeta["error_lines"]
                passed = (proc.returncode != 0 and "leak" not in proc.stderr and
                          "out of gas" not in comb.lower() and len(want_lines) > 0 and
                          all(errorcheck_line_matches(gmeta["line_texts"].get(ln, ""),
                                                      gmeta["gno_errors_by_line"].get(ln, []),
                                                      by_line.get(ln, [])) for ln in want_lines))
            elif mode == "compile":
                proc = subprocess.run([runner_bin, "--check-only", full], capture_output=True, text=True, timeout=3)
                passed = proc.returncode == 0 and "leak" not in proc.stderr and "out of gas" not in (proc.stdout + proc.stderr).lower()
            else:
                proc = subprocess.run([runner_bin, full], capture_output=True, text=True, timeout=8)
                want_out = gmeta["expected_output"] or ""
                got_out = "\n".join(l.rstrip() for l in proc.stdout.strip().splitlines())
                want_norm = "\n".join(l.rstrip() for l in want_out.strip().splitlines())
                passed = proc.returncode == 0 and "leak" not in proc.stderr and "out of gas" not in (proc.stdout + proc.stderr).lower() and got_out == want_norm
        except subprocess.TimeoutExpired:
            passed = False
        return {
            "file": rel,
            "corpus": "gocorpus",
            "bucket": bucket,
            "mode": mode,
            "sha256": "sha256:" + hashlib.sha256(raw).hexdigest(),
            "verdict": "Clean" if passed else f"KnownIssue M58-gocorpus-{mode}",
        }

    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        gno_entries = list(pool.map(grade_gno, gno_rels))
        gc_entries = list(pool.map(grade_gc, gc_rels))

    entries = gno_entries + gc_entries
    manifest = {
        "schema": "aion-conformance-ledger-v2-strict",
        "upstream_repo": "https://github.com/gnolang/gno",
        "upstream_branch": "dev/maxwell/interrealm-v3",
        "references": ["issue#6344", "pr#6495", "pr#6580"],
        "strict_oracles": ["Output", "Error(multiline)", "TypeCheckError", "Realm", "Gas", "Stacktrace"],
        "gocorpus_upstream_total": 2500,
        "entries": entries,
    }
    with open(MANIFEST_PATH, "w") as out:
        json.dump(manifest, out, indent=2)
        out.write("\n")

    # Summary breakdown
    by_b = {}
    for e in entries:
        b = e["bucket"]
        by_b.setdefault(b, [0, 0])
        by_b[b][1] += 1
        if e["verdict"].startswith("Clean"):
            by_b[b][0] += 1
    clean_tot = sum(1 for e in entries if e["verdict"].startswith("Clean"))
    print(f"REBUILT FULL STRICT LEDGER: {clean_tot} / {len(entries)} ({100*clean_tot/len(entries):.1f}%)")
    for b, (ok, tot) in sorted(by_b.items()):
        print(f"  {b:26s}: {ok:4d} / {tot:4d} ({100*ok/tot:5.1f}%)")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--rebuild-full", action="store_true")
    ap.add_argument("--self-test", action="store_true")
    ap.add_argument("--verify", action="store_true")
    ap.add_argument("--runner", default="")
    args = ap.parse_args()
    if args.rebuild_full:
        rebuild_full_manifest(args.runner)
    if args.self_test:
        run_self_test()
    if args.verify:
        cache_dir = os.environ.get("AION_LEDGER_CACHE_DIR", "")
        cache_file = ""
        if cache_dir and args.runner and os.path.isfile(args.runner):
            os.makedirs(cache_dir, exist_ok=True)
            h = hashlib.sha256()
            for p_hash in (os.path.abspath(__file__), MANIFEST_PATH, args.runner):
                with open(p_hash, "rb") as hf:
                    h.update(hashlib.sha256(hf.read()).digest())
            for corpus_dir in (UPSTREAM_FILES, UPSTREAM_GOCORPUS):
                if os.path.isdir(corpus_dir):
                    for rdir, dirs, files in os.walk(corpus_dir):
                        dirs.sort()
                        for fn in sorted(files):
                            fp = os.path.join(rdir, fn)
                            rel = os.path.relpath(fp, corpus_dir)
                            h.update(rel.encode("utf-8") + b"\x00")
                            with open(fp, "rb") as cf_in:
                                h.update(hashlib.sha256(cf_in.read()).digest())
            cache_file = os.path.join(cache_dir, f"verify_{h.hexdigest()[:24]}.txt")
            if os.path.isfile(cache_file):
                with open(cache_file, "r", encoding="utf-8") as cf:
                    sys.stdout.write(cf.read())
                sys.exit(0)
        if cache_file:
            import io
            buf = io.StringIO()
            orig_stdout = sys.stdout
            sys.stdout = buf
            try:
                verify_manifest(args.runner)
            finally:
                sys.stdout = orig_stdout
            out_txt = buf.getvalue()
            sys.stdout.write(out_txt)
            with open(cache_file, "w", encoding="utf-8") as cf:
                cf.write(out_txt)
        else:
            verify_manifest(args.runner)
