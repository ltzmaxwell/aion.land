#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# A validator that cannot save a committed block must stop, not carry on.
#   val0 (power 10) decides blocks on its own; val1 and val2 (power 1) follow it.
#   1. val1's block file becomes unwritable -> val1 must print the reason and exit
#      with status 1.
#   2. The file comes back with a half-written last line (what a full disk leaves)
#      -> val1 must resume, and a later start must replay every block it saved.
# =============================================================================

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AION_GNOLAND="${AION_GNOLAND:-$ROOT_DIR/bin/gnoland}"
# Uses six ports from here: p2p and rpc for each validator.
DISK_PORT_BASE="${DISK_PORT_BASE:-38990}"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/cons_disk.XXXXXX")"
PIDS=("" "" "")
cleanup() {
    for p in "${PIDS[@]}"; do
        if [[ -n "$p" ]]; then kill "$p" 2>/dev/null || true; wait "$p" 2>/dev/null || true; fi
    done
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

fail() {
    echo "ERROR: $1" >&2
    for i in 0 1 2; do echo "--- val$i.log ---" >&2; tail -n 15 "$TMP_DIR/val$i.log" | cut -c1-300 >&2 || true; done
    exit 1
}

for i in 0 1 2; do
    "$AION_GNOLAND" secrets init "disk-val$i" --data-dir "$TMP_DIR/val$i/secrets" >/dev/null
done
python3 - "$TMP_DIR" <<'PY'
import datetime, json, sys
d = sys.argv[1]
vals = []
for i, power in enumerate((10, 1, 1)):
    key = json.load(open(f"{d}/val{i}/secrets/priv_validator_key.json"))
    vals.append({"address": key["address"], "pub_key": key["pub_key"], "power": str(power), "name": f"val{i}"})
json.dump({
    "genesis_time": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "chain_id": "disk-error",
    "consensus_params": {
        "Block": {"MaxTxBytes": "1000000", "MaxDataBytes": "2000000", "MaxBlockBytes": "0", "MaxGas": "3000000000", "TimeIotaMS": "100"},
        "Validator": {"PubKeyTypeURLs": ["/tm.PubKeyEd25519"]},
    },
    "validators": vals,
    "app_hash": None,
    "app_state": {"@type": "/gno.GenesisState", "balances": [], "txs": []},
}, open(f"{d}/genesis.json", "w"), indent=2)
PY

start_val() {
    local i="$1" peers=()
    if [[ "$i" -ne 0 ]]; then peers=(--peers "127.0.0.1:${DISK_PORT_BASE}"); fi
    "$AION_GNOLAND" consensus-val --genesis "$TMP_DIR/genesis.json" \
        --priv-val-key "$TMP_DIR/val$i/secrets/priv_validator_key.json" \
        ${peers[@]+"${peers[@]}"} \
        --p2p-port $((DISK_PORT_BASE + 2 * i)) --rpc-port $((DISK_PORT_BASE + 2 * i + 1)) \
        --data-dir "$TMP_DIR/val$i/data" --moniker "val$i" >>"$TMP_DIR/val$i.log" 2>&1 &
    PIDS[i]=$!
}

# Height of val1, or 0 while it does not answer.
height() {
    curl -sf "http://127.0.0.1:$((DISK_PORT_BASE + 3))/status" 2>/dev/null |
        python3 -c 'import json,sys; print(int(json.load(sys.stdin)["result"]["sync_info"]["latest_block_height"]))' 2>/dev/null || echo 0
}

wait_height() {
    for _ in $(seq 1 240); do
        if [[ "$(height)" -ge "$1" ]]; then return 0; fi
        kill -0 "${PIDS[1]}" 2>/dev/null || return 1
        sleep 0.25
    done
    return 1
}

BLOCKS="$TMP_DIR/val1/data/cons_blocks.hex"

echo "[1/2] val1's block file becomes unwritable -> val1 must stop"
for i in 0 1 2; do start_val "$i"; done
wait_height 2 || fail "val1 did not reach height 2"
mv "$BLOCKS" "$BLOCKS.saved"
mkdir "$BLOCKS"
for _ in $(seq 1 80); do
    kill -0 "${PIDS[1]}" 2>/dev/null || break
    sleep 0.25
done
if kill -0 "${PIDS[1]}" 2>/dev/null; then
    fail "val1 kept running (height $(height)) after it failed to save a block"
fi
STATUS=0
wait "${PIDS[1]}" || STATUS=$?
PIDS[1]=""
[[ "$STATUS" -eq 1 ]] || fail "expected exit status 1, got $STATUS"
grep -q "CRITICAL \[AION_CONS\] STOP: block [0-9]* was not saved" "$TMP_DIR/val1.log" || fail "no clear message about the unsaved block"
echo "  [OK] exit status 1, log says: $(grep -o 'STOP: block [0-9]* was not saved' "$TMP_DIR/val1.log")"

echo "[2/2] Restart on a file with a half-written last line -> val1 must resume"
rmdir "$BLOCKS"
SAVED_H="$(wc -l <"$BLOCKS.saved" | tr -d ' ')"
{ cat "$BLOCKS.saved"; tail -n 1 "$BLOCKS.saved" | cut -c1-200 | tr -d '\n'; } >"$BLOCKS"
start_val 1
wait_height $((SAVED_H + 2)) || fail "val1 did not resume after height $SAVED_H"
kill "${PIDS[1]}"; wait "${PIDS[1]}" 2>/dev/null || true
SAVED_NOW="$(awk -F'|' 'NF == 2 && length($2) > 100' "$BLOCKS" | wc -l | tr -d ' ')"
start_val 1
wait_height 1 || fail "val1 did not start again"
grep "READY moniker=val1" "$TMP_DIR/val1.log" | tail -n 1 | grep -q "restored_height=${SAVED_NOW} " ||
    fail "val1 saved $SAVED_NOW blocks but replayed fewer"
echo "  [OK] resumed after height $SAVED_H; the next start replayed all $SAVED_NOW saved blocks"

echo "CONSENSUS_DISK_ERROR_PASS"
