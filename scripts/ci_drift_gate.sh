#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# Aion.land Unified Upstream Drift & Full Verification Gate
#
# Runs EVERY formal verification, VM parity, TM2 cluster, Aion.land binary,
# live Go <-> Pure-Aion differential/P2P/consensus interop, concurrency
# benchmark, storage scale benchmark, and 4-node testchain gate end-to-end.
# =============================================================================

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "========================================================================="
echo " Aion.land Unified Upstream Drift Gate (Full Monorepo + Live Go Interop)"
echo "========================================================================="

echo ""
echo "=== [1/10] GnoVM Certification (Z3) + Interrealm (226/226) + Core (19/19) + Natives + Hardening ==="
make gnovm
python3 scripts/gnovm_test.py interrealm
python3 scripts/gnovm_test.py core_
python3 - <<'PY'
import subprocess
out = subprocess.check_output(["./bin/gnovm", "packages/gnovm/tests/files/milestone_d_natives.gno"]).decode()
expected = """keccak_size: 32
keccak_empty: c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470
keccak_abc: 4e03657aea45a94fc7d47ba826c8d667c0d1e6e33a64a036ec44f58fa12d6c45
keccak_hello: 1c8aff950685c2ed4bc3174f3472287b56d9517b9c948127319a09a7a36deac8
modexp_max: 1024
modexp_3_5_13: 09
modexp_2_256: 00000000000000000000000000000000000000000000000000000000000000bd
modexp_mod1: 00
modexp_mod0: 0000
modexp_oversized_nil: true
json_marshal: {"user_name":"alice","bio":"builder"} err: <nil>
json_indent_ok: true
json_unmarshal: bob 42  true err: <nil>
"""
assert out == expected, f"MILESTONE_D_NATIVES MISMATCH:\n{out}"
print("MILESTONE_D_NATIVES_OK (keccak256 + modexp + encoding/json struct tags)")
h_out = subprocess.check_output(["./bin/gnovm", "packages/gnovm/tests/files/hardening_audit_v2.gno"]).decode()
assert "lazy_keccak_diff: true" in h_out, f"HARDENING_AUDIT_V2 MISMATCH:\n{h_out}"
assert "unmarshal_map_ok: true false" in h_out, f"HARDENING_AUDIT_V2 MISMATCH:\n{h_out}"
assert 'outer_marshal: {"id":5,"display_role":"r","Tag":"keep","data":"aGk=","big_u":18446744073709551615,"str_num":"9"} true' in h_out, f"HARDENING_AUDIT_V2 MISMATCH:\n{h_out}"
assert "nan_err: true" in h_out, f"HARDENING_AUDIT_V2 MISMATCH:\n{h_out}"
print("HARDENING_AUDIT_V2_OK (C-C2/C-C3/C-C4/C-H1/C-H2/C-H6/C-H7/C-M1/C-M2/C-M3)")
for p, want in [
    ("packages/gnovm/tests/files/a42.gno", "[1 0 0 0 0 0 0 0]"),
    ("packages/gnovm/tests/files/str4.gno", "true"),
    ("packages/gnovm/tests/files/time0.gno", "2009-02-13 23:31:30 +0000 UTC"),
    ("packages/gnovm/tests/files/time1.gno", "2009-11-10 23:04:05 +0000 UTC 4"),
    ("packages/gnovm/tests/files/time3.gno", "23 4 5"),
    ("packages/gnovm/tests/files/time6.gno", "1985-04-12 23:20:50.52 +0000 UTC"),
    ("packages/gnovm/tests/files/time13.gno", "23 4 5"),
    ("packages/gnovm/tests/files/time16.gno", "false"),
    ("packages/gnovm/tests/files/zrealm_b64_encode_dst.gno", "aGk="),
    ("packages/gnovm/tests/files/alias_crosspkg_realm.gno", "ok"),
    ("packages/gnovm/tests/files/type_alias.gno", "ok"),
    ("packages/gnovm/tests/gocorpus/utf.go", ""),
]:
    res = subprocess.run(["./bin/gnovm", p], capture_output=True, text=True)
    assert res.returncode == 0 and "leak" not in res.stderr, f"{p}: rc={res.returncode} err={res.stderr}"
    assert want in res.stdout, f"{p}: want {want!r} in {res.stdout!r}"
print("STDLIB_AND_LEAK_REGRESSION_GUARDS_OK")
PY

echo ""
echo "=== [2/10] TM2 1:1 Pure-Aion Full Verification Gate (29 packages incl. bptree + bin/tm2d + 5-process live cluster) ==="
bash scripts/verify_tm2.sh

echo ""
echo "=== [3/10] Aion.land 1:1 Full Verification Gate (14 packages + packages/llm + bin/{gnoland,gnokey,gnoweb}) ==="
bash scripts/verify_aionland.sh

echo ""
echo "=== [4/10] Live Differential Testbed vs Real Upstream Go gnoland (DIFF_TESTBED_PASS) ==="
bash scripts/diff_testbed.sh

echo ""
echo "=== [5/10] Live Mixed Go <-> Pure-Aion Encrypted TCP P2P Gate (MIXED_P2P_PASS) ==="
bash scripts/mixed_p2p_test.sh

echo ""
echo "=== [6/10] Live Mixed Go <-> Pure-Aion 2-Validator 50/50 BFT2 Consensus Gate (MIXED_CONSENSUS_PASS) ==="
bash scripts/mixed_consensus_test.sh

echo ""
echo "=== [7/10] Live Mixed 4-Validator (2 Go + 2 Pure-Aion) BFT2 Consensus Gate (MIXED_4NODE_CONSENSUS_PASS) ==="
bash scripts/mixed_4node_consensus_test.sh

echo ""
echo "=== [8/10] Live Multi-Threaded Snapshot-Isolated Concurrent RPC Benchmark vs Go (BENCH_CONCURRENT_PASS) ==="
bash scripts/bench_concurrent.sh

echo ""
echo "=== [9/10] Indexed Compacting Persistent Storage Scale Benchmark: 10k Accounts + 500 Blocks (BENCH_STORAGE_SCALE_PASS) ==="
bash scripts/bench_storage_scale.sh

echo ""
echo "=== [10/10] Local 4-Validator Testchain Lifecycle + Demo + Chaos Failover ==="
trap 'bash scripts/testchain.sh down >/dev/null 2>&1 || true' EXIT
bash scripts/testchain.sh up
bash scripts/testchain.sh demo
bash scripts/testchain.sh chaos
bash scripts/testchain.sh down
trap - EXIT

echo ""
echo "========================================================================="
echo "CI_DRIFT_GATE_PASS"
echo "========================================================================="
