#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# Milestone B: Live Multi-Threaded Snapshot-Isolated Concurrent RPC Benchmark
# Compares Real Upstream Go `gnoland` vs. Pure-Aion `./bin/gnoland` (4-thread RpcPool)
# under 50 concurrent HTTP query clients WHILE blocks actively commit!
# =============================================================================

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AION_GNOLAND="${AION_GNOLAND:-$ROOT_DIR/bin/gnoland}"
UPSTREAM_GNOLAND="${UPSTREAM_GNOLAND:-/tmp/upstream_gnoland}"
UPSTREAM_GENESIS_DIR="${UPSTREAM_GENESIS_DIR:-$ROOT_DIR/../aion/.upstream_gno/gno.land/genesis}"
GNOROOT_DIR="${GNOROOT_DIR:-$ROOT_DIR/../aion/.upstream_gno}"

CONCURRENCY="${CONCURRENCY:-50}"
TOTAL_REQS="${TOTAL_REQS:-2000}"
GO_RPC_PORT=39357
GO_P2P_PORT=39356
AION_RPC_PORT=39457
AION_P2P_PORT=39456

for bin in "$AION_GNOLAND" "$UPSTREAM_GNOLAND"; do
    if [[ ! -x "$bin" ]]; then
        echo "ERROR: required binary not executable: $bin" >&2
        exit 1
    fi
done

TMP_DIR="$(mktemp -d /tmp/bench_conc.XXXXXX)"
CUR_PID=""
cleanup() {
    if [[ -n "$CUR_PID" ]]; then kill "$CUR_PID" 2>/dev/null || true; wait "$CUR_PID" 2>/dev/null || true; fi
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

run_hammer() {
    local label="$1"
    local port="$2"
    local pid="$3"
    python3 - "$label" "$port" "$pid" "$CONCURRENCY" "$TOTAL_REQS" <<'PY'
import concurrent.futures, json, subprocess, sys, time, urllib.request

label, port, pid, conc, total = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5])
base = f"http://127.0.0.1:{port}"
test_addr = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"

def get_height():
    with urllib.request.urlopen(f"{base}/status", timeout=5) as r:
        d = json.load(r)
        return int(d["result"]["sync_info"]["latest_block_height"])

def get_rss_mb():
    out = subprocess.check_output(["ps", "-o", "rss=", "-p", str(pid)]).decode().strip()
    return int(out) / 1024.0 if out else 0.0

payload_bal = json.dumps({"jsonrpc":"2.0","id":1,"method":"abci_query","params":{"path":f"bank/balances/{test_addr}","data":""}}).encode()
payload_acc = json.dumps({"jsonrpc":"2.0","id":2,"method":"abci_query","params":{"path":f"auth/accounts/{test_addr}","data":""}}).encode()

def one_req(i):
    t0 = time.perf_counter()
    try:
        kind = i % 4
        if kind == 0:
            with urllib.request.urlopen(f"{base}/status", timeout=5) as r:
                d = json.loads(r.read())
                ok = (r.status == 200 and not d.get("error") and int(d["result"]["sync_info"]["latest_block_height"]) >= 1)
        elif kind == 1:
            req = urllib.request.Request(f"{base}/", data=payload_bal, headers={"Content-Type":"application/json"})
            with urllib.request.urlopen(req, timeout=5) as r:
                d = json.loads(r.read())
                resp = (d.get("result") or {}).get("response") or {}
                rb = resp.get("ResponseBase") or {}
                ok = (r.status == 200 and not d.get("error") and rb.get("Error") is None and bool(rb.get("Data") or resp.get("Value")))
        elif kind == 2:
            req = urllib.request.Request(f"{base}/", data=payload_acc, headers={"Content-Type":"application/json"})
            with urllib.request.urlopen(req, timeout=5) as r:
                d = json.loads(r.read())
                resp = (d.get("result") or {}).get("response") or {}
                rb = resp.get("ResponseBase") or {}
                ok = (r.status == 200 and not d.get("error") and rb.get("Error") is None and bool(rb.get("Data") or resp.get("Value")))
        else:
            with urllib.request.urlopen(f"{base}/block?height=1", timeout=5) as r:
                d = json.loads(r.read())
                ok = (r.status == 200 and not d.get("error") and int(d["result"]["block"]["header"]["height"]) == 1)
        dt_ms = (time.perf_counter() - t0) * 1000.0
        return ok, dt_ms
    except Exception:
        dt_ms = (time.perf_counter() - t0) * 1000.0
        return False, dt_ms

h_before = get_height()
rss_before = get_rss_mb()
t_start = time.perf_counter()
lats = []
errs = 0
with concurrent.futures.ThreadPoolExecutor(max_workers=conc) as ex:
    for ok, dt in ex.map(one_req, range(total)):
        if ok:
            lats.append(dt)
        else:
            errs += 1
elapsed = time.perf_counter() - t_start
h_end_load = get_height()
# Wait briefly if benchmark completed in < 0.7s so at least 1 block interval ticks post-load
if elapsed < 0.7:
    time.sleep(0.7 - elapsed)
h_after = get_height()
rss_after = get_rss_mb()
lats.sort()
p50 = lats[int(len(lats) * 0.50)] if lats else 0.0
p95 = lats[int(len(lats) * 0.95)] if lats else 0.0
p99 = lats[int(len(lats) * 0.99)] if lats else 0.0
rps = total / elapsed if elapsed > 0 else 0.0
print(f"  [{label}] reqs={total} conc={conc} ok={len(lats)} errs={errs} rps={rps:.1f}/s p50={p50:.2f}ms p95={p95:.2f}ms p99={p99:.2f}ms blocks={h_before}->{h_end_load} (post-tick={h_after}, +{h_after-h_before}) rss={rss_before:.1f}MB->{rss_after:.1f}MB")
assert errs == 0, f"{label} had {errs} HTTP/JSON errors!"
assert h_after > h_before, f"{label} stalled consensus ({h_before} -> {h_after})!"
PY
}

echo "========================================================================="
echo " Live Concurrent RPC Query Benchmark (${CONCURRENCY} Clients, ${TOTAL_REQS} Reqs)"
echo "========================================================================="

# 1. Benchmark Upstream Go gnoland
echo "[1/2] Benchmarking real upstream Go gnoland..."
GO_DATA="$TMP_DIR/go_data"
CLEAN_GNOROOT="$TMP_DIR/gnoroot"
mkdir -p "$GO_DATA/config" "$CLEAN_GNOROOT/examples"
ln -s "$GNOROOT_DIR/gnovm" "$CLEAN_GNOROOT/gnovm"
: > "$TMP_DIR/empty.jsonl"
"$UPSTREAM_GNOLAND" config init -config-path "$GO_DATA/config/config.toml" >/dev/null 2>&1
"$UPSTREAM_GNOLAND" config set -config-path "$GO_DATA/config/config.toml" rpc.laddr "tcp://127.0.0.1:${GO_RPC_PORT}" >/dev/null 2>&1
"$UPSTREAM_GNOLAND" config set -config-path "$GO_DATA/config/config.toml" p2p.laddr "tcp://127.0.0.1:${GO_P2P_PORT}" >/dev/null 2>&1
"$UPSTREAM_GNOLAND" config set -config-path "$GO_DATA/config/config.toml" consensus.timeout_commit 500ms >/dev/null 2>&1
"$UPSTREAM_GNOLAND" config set -config-path "$GO_DATA/config/config.toml" consensus.create_empty_blocks true >/dev/null 2>&1

"$UPSTREAM_GNOLAND" start -lazy -chainid dev -data-dir "$GO_DATA" -genesis "$GO_DATA/genesis.json" -gnoroot-dir "$CLEAN_GNOROOT" \
    -genesis-balances-file "$UPSTREAM_GENESIS_DIR/genesis_balances.txt" -genesis-txs-file "$TMP_DIR/empty.jsonl" \
    -skip-genesis-sig-verification -log-level error >"$TMP_DIR/go_init.log" 2>&1 &
IPID=$!
INIT_OK=0
for _ in $(seq 1 150); do
    if python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$GO_DATA/genesis.json" 2>/dev/null; then
        INIT_OK=1
        break
    fi
    sleep 0.1
done
kill "$IPID" 2>/dev/null || true; wait "$IPID" 2>/dev/null || true
if [[ "$INIT_OK" -ne 1 ]]; then
    echo "ERROR: upstream Go lazy init did not write valid genesis.json within 15s" >&2
    cat "$TMP_DIR/go_init.log" >&2 || true
    exit 1
fi
rm -rf "$GO_DATA/db" "$GO_DATA/wal"

"$UPSTREAM_GNOLAND" start -chainid dev -data-dir "$GO_DATA" -genesis "$GO_DATA/genesis.json" -gnoroot-dir "$CLEAN_GNOROOT" \
    -skip-genesis-sig-verification -log-level error >"$TMP_DIR/go.log" 2>&1 &
CUR_PID=$!
GO_READY=0
for _ in $(seq 1 80); do
    H="$(curl -sf "http://127.0.0.1:${GO_RPC_PORT}/status" 2>/dev/null | python3 -c 'import json,sys; print(int(json.load(sys.stdin)["result"]["sync_info"]["latest_block_height"]))' 2>/dev/null || echo 0)"
    if [[ "$H" -ge 1 ]]; then GO_READY=1; break; fi
    sleep 0.2
done
if [[ "$GO_READY" -ne 1 ]]; then
    echo "ERROR: upstream Go gnoland failed to reach height >= 1!" >&2
    tail -n 30 "$TMP_DIR/go.log" >&2 || true
    exit 1
fi
run_hammer "Go gnoland" "$GO_RPC_PORT" "$CUR_PID"
kill "$CUR_PID" 2>/dev/null || true; wait "$CUR_PID" 2>/dev/null || true; CUR_PID=""

# 2. Benchmark Pure-Aion gnoland (Multi-Threaded Snapshot-Isolated RpcPool)
echo "[2/2] Benchmarking Pure-Aion gnoland (Snapshot-Isolated RpcPool)..."
AION_DATA="$TMP_DIR/aion_data"
mkdir -p "$AION_DATA"
"$AION_GNOLAND" start \
    --chain-id dev \
    --val-index 0 \
    --val-count 1 \
    --rpc-port "$AION_RPC_PORT" \
    --p2p-port "$AION_P2P_PORT" \
    --data-dir "$AION_DATA" \
    --block-ms 500 \
    --genesis-balances "$UPSTREAM_GENESIS_DIR/genesis_balances.txt" \
    >"$TMP_DIR/aion.log" 2>&1 &
CUR_PID=$!
AION_READY=0
for _ in $(seq 1 80); do
    H="$(curl -sf "http://127.0.0.1:${AION_RPC_PORT}/status" 2>/dev/null | python3 -c 'import json,sys; print(int(json.load(sys.stdin)["result"]["sync_info"]["latest_block_height"]))' 2>/dev/null || echo 0)"
    if [[ "$H" -ge 1 ]]; then AION_READY=1; break; fi
    sleep 0.2
done
if [[ "$AION_READY" -ne 1 ]]; then
    echo "ERROR: Pure-Aion gnoland failed to reach height >= 1!" >&2
    tail -n 30 "$TMP_DIR/aion.log" >&2 || true
    exit 1
fi
run_hammer "Pure-Aion gnoland (RpcPool)" "$AION_RPC_PORT" "$CUR_PID"
kill "$CUR_PID" 2>/dev/null || true; wait "$CUR_PID" 2>/dev/null || true; CUR_PID=""

echo "========================================================================="
echo "BENCH_CONCURRENT_PASS"
echo "========================================================================="
