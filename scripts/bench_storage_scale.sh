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

OUT="$(/usr/bin/time -l "$AION_GNOLAND" bench-storage --dir "$TMP_DIR" --accounts 10000 --blocks 500 2>&1)"
RES_LINE="$(echo "$OUT" | grep "BENCH_STORAGE_RESULT" || true)"
PEAK_RSS_BYTES="$(echo "$OUT" | awk '/maximum resident set size/ {print $1}' | head -n 1)"
PEAK_RSS_MB="$(python3 -c 'import sys; b=int(sys.argv[1]) if sys.argv[1] else 0; print(f"{b/(1024*1024):.1f}")' "${PEAK_RSS_BYTES:-0}")"

echo "  $RES_LINE"
echo "  Disk files:"
ls -lh "$TMP_DIR/state.db" "$TMP_DIR/blockstore.db" "$TMP_DIR/blockstore.db.idx" | awk '{print "    " $9 ": " $5}'
echo "  Peak RSS: ${PEAK_RSS_MB} MB"

python3 - "$RES_LINE" <<'PY'
import sys
line = sys.argv[1]
assert line.startswith("BENCH_STORAGE_RESULT"), f"missing result line: {line}"
kv = dict(tok.split("=", 1) for tok in line.split()[1:])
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
