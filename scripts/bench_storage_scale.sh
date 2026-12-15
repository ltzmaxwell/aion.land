#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# Milestone C: Indexed Compacting Persistent Storage Scale Benchmark
# Seeds 10,000 accounts + commits 500 blocks (12,500 hot-account state updates
# triggering automatic crash-safe atomic WAL compaction + binary blocks.idx),
# verifies O(1) cold restart recovery, 100 random O(1) indexed block seeks,
# disk footprint reduction, and peak process RSS.
# =============================================================================

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AION_GNOLAND="${AION_GNOLAND:-$ROOT_DIR/bin/gnoland}"

if [[ ! -x "$AION_GNOLAND" ]]; then
    echo "ERROR: $AION_GNOLAND not executable" >&2
    exit 1
fi

TMP_DIR="$(mktemp -d /tmp/bench_storage.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "========================================================================="
echo " Milestone C: Storage Scale Benchmark (10,000 Accounts + 500 Blocks)"
echo "========================================================================="

python3 - "$AION_GNOLAND" "$TMP_DIR" <<'PY'
import os, resource, subprocess, sys

aion_bin, tmp_dir = sys.argv[1], sys.argv[2]
proc = subprocess.run(
    [aion_bin, "bench-storage", "--dir", tmp_dir, "--accounts", "10000", "--blocks", "500"],
    stdout=subprocess.PIPE,
    stderr=subprocess.STDOUT,
    text=True,
)
if proc.returncode != 0:
    print(proc.stdout, file=sys.stderr)
    sys.exit(proc.returncode)

res_line = ""
for ln in proc.stdout.splitlines():
    if "BENCH_STORAGE_RESULT" in ln:
        res_line = ln.strip()
        break

rusage = resource.getrusage(resource.RUSAGE_CHILDREN)
# macOS reports ru_maxrss in bytes; Linux reports KiB
if sys.platform == "darwin":
    peak_rss_mb = rusage.ru_maxrss / (1024.0 * 1024.0)
else:
    peak_rss_mb = rusage.ru_maxrss / 1024.0

print(f"  {res_line}")
print("  Disk files:")
for fname in ("state.db", "blockstore.db", "blockstore.db.idx"):
    fpath = os.path.join(tmp_dir, fname)
    sz = os.path.getsize(fpath) if os.path.exists(fpath) else 0
    if sz >= 1024 * 1024:
        sz_s = f"{sz / (1024.0 * 1024.0):.2f} MiB"
    elif sz >= 1024:
        sz_s = f"{sz / 1024.0:.1f} KiB"
    else:
        sz_s = f"{sz} B"
    print(f"    {fpath}: {sz_s}")
print(f"  Peak RSS: {peak_rss_mb:.1f} MB")

assert res_line.startswith("BENCH_STORAGE_RESULT"), f"missing result line: {proc.stdout}"
kv = dict(tok.split("=", 1) for tok in res_line.split()[1:])
assert int(kv["accounts"]) == 10000
assert int(kv["blocks"]) == 500
assert int(kv["live_keys"]) == 10000
assert int(kv["compactions"]) >= 1, f"expected >= 1 automatic compaction, got {kv}"
assert int(kv["compacted_kv_bytes"]) < int(kv["peak_kv_bytes"]), f"expected WAL shrink: {kv}"
assert int(kv["seeks_100_ok"]) == 100, f"expected 100/100 O(1) seeks OK, got {kv}"
assert int(kv["acc_verify"]) == 1, "account 9999 missing after reopen!"
print(f"  [OK] Auto-compacted WAL: {int(kv['peak_kv_bytes'])/1024:.1f} KB -> {int(kv['compacted_kv_bytes'])/1024:.1f} KB ({kv['compactions']} atomic compaction(s))")
print(f"  [OK] O(1) indexed blockstore reopen: {kv['bs_idx_reopen_ms']}ms | 100 random seeks: {kv['seeks_100_ms']}ms")
print(f"  [OK] Cold DiskKV replay (10,000 live accounts): {kv['kv_reopen_ms']}ms")
PY

echo "========================================================================="
echo "BENCH_STORAGE_SCALE_PASS"
echo "========================================================================="
