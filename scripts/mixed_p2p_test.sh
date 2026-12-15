#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# Live Mixed Go <-> Pure-Aion Encrypted Binary TCP P2P Integration Gate
#   Peer A: Real Upstream Go `gnoland` (/tmp/upstream_gnoland)
#   Peer B: Pure-Aion `./bin/gnoland p2p-bridge` + `./bin/gnokey`
#
# Proves over real encrypted POSIX TCP (NOT RPC):
#   1. X25519 + HKDF-SHA256 + 1044B ChaCha20-Poly1305 SecretConnection + Ed25519 AuthSigMessage
#   2. Exact TM2 NodeInfo (Field 1 VersionSet + Field 2 NetAddress + Field 6 Channels + Field 8 Other)
#   3. Real upstream Go `/net_info` accepts & lists our Pure-Aion peer (`n_peers >= 1`)
#   4. MConnection Ping/Pong keepalive over encrypted binary stream
#   5. BlockchainReactor (0x40) StatusRequest/StatusResponse & BlockRequest/BlockResponse syncing a real Go block
#   6. MempoolReactor (0x30 /tm.TxMessage) injecting a Pure-Aion `./bin/gnokey`-signed `bank.MsgSend`
#      directly over encrypted P2P -> Go accepts, mines into a block, and updates balances!
# =============================================================================

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AION_GNOLAND="${AION_GNOLAND:-$ROOT_DIR/bin/gnoland}"
AION_GNOKEY="${AION_GNOKEY:-$ROOT_DIR/bin/gnokey}"
UPSTREAM_GNOLAND="${UPSTREAM_GNOLAND:-/tmp/upstream_gnoland}"
UPSTREAM_GENESIS_DIR="${UPSTREAM_GENESIS_DIR:-$ROOT_DIR/../aion/.upstream_gno/gno.land/genesis}"
GNOROOT_DIR="${GNOROOT_DIR:-$ROOT_DIR/../aion/.upstream_gno}"

CHAIN_ID="dev"
UP_RPC_PORT=38657
UP_P2P_PORT=38656

TEST1_MNEMONIC="source bonus chronic canvas draft south burst lottery vacant surface solve popular case indicate oppose farm nothing bullet exhibit title speed wink action roast"
TEST1_ADDR="g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
RECV_ADDR="g1f4v282mwyhu29afke4vq5r2xzcm6z3ftnugcnv"
SEND_AMT="12345ugnot"

for bin in "$AION_GNOLAND" "$AION_GNOKEY" "$UPSTREAM_GNOLAND"; do
    if [[ ! -x "$bin" ]]; then
        echo "ERROR: required binary not executable: $bin" >&2
        exit 1
    fi
done

TMP_DIR="$(mktemp -d /tmp/mixed_p2p.XXXXXX)"
UP_PID=""
BRIDGE_PID=""

cleanup() {
    if [[ -n "$BRIDGE_PID" ]]; then kill "$BRIDGE_PID" 2>/dev/null || true; fi
    if [[ -n "$UP_PID" ]]; then kill "$UP_PID" 2>/dev/null || true; fi
    wait "$BRIDGE_PID" 2>/dev/null || true
    wait "$UP_PID" 2>/dev/null || true
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

echo "========================================================================="
echo " Live Mixed Go <-> Pure-Aion Encrypted Binary TCP P2P Gate"
echo "========================================================================="

UP_DATA="$TMP_DIR/upstream_data"
CLEAN_GNOROOT="$TMP_DIR/gnoroot"
KEY_HOME="$TMP_DIR/gnokey_home"
mkdir -p "$UP_DATA/config" "$CLEAN_GNOROOT/examples" "$KEY_HOME"
ln -s "$GNOROOT_DIR/gnovm" "$CLEAN_GNOROOT/gnovm"
: > "$TMP_DIR/empty_genesis_txs.jsonl"

"$UPSTREAM_GNOLAND" config init -config-path "$UP_DATA/config/config.toml" >/dev/null 2>&1
"$UPSTREAM_GNOLAND" config set -config-path "$UP_DATA/config/config.toml" rpc.laddr "tcp://127.0.0.1:${UP_RPC_PORT}" >/dev/null 2>&1
"$UPSTREAM_GNOLAND" config set -config-path "$UP_DATA/config/config.toml" p2p.laddr "tcp://127.0.0.1:${UP_P2P_PORT}" >/dev/null 2>&1
"$UPSTREAM_GNOLAND" config set -config-path "$UP_DATA/config/config.toml" consensus.timeout_commit 250ms >/dev/null 2>&1
"$UPSTREAM_GNOLAND" config set -config-path "$UP_DATA/config/config.toml" consensus.create_empty_blocks true >/dev/null 2>&1

# Generate authentic upstream genesis.json and fund test1
"$UPSTREAM_GNOLAND" start -lazy \
    -chainid "$CHAIN_ID" \
    -data-dir "$UP_DATA" \
    -genesis "$UP_DATA/genesis.json" \
    -gnoroot-dir "$CLEAN_GNOROOT" \
    -genesis-balances-file "$UPSTREAM_GENESIS_DIR/genesis_balances.txt" \
    -genesis-txs-file "$TMP_DIR/empty_genesis_txs.jsonl" \
    -skip-genesis-sig-verification \
    -log-level error \
    >"$TMP_DIR/upstream_init.log" 2>&1 &
INIT_PID=$!
INIT_OK=0
for _ in $(seq 1 150); do
    if python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$UP_DATA/genesis.json" 2>/dev/null; then
        INIT_OK=1
        break
    fi
    sleep 0.1
done
kill "$INIT_PID" 2>/dev/null || true
wait "$INIT_PID" 2>/dev/null || true
if [[ "$INIT_OK" -ne 1 ]]; then
    echo "ERROR: upstream gnoland lazy init did not write valid genesis.json within 15s" >&2
    cat "$TMP_DIR/upstream_init.log" >&2 || true
    exit 1
fi
rm -rf "$UP_DATA/db" "$UP_DATA/wal"

python3 - "$UP_DATA/genesis.json" "$UPSTREAM_GENESIS_DIR/genesis_balances.txt" <<'PY'
import json, sys
path, bal_txt = sys.argv[1], sys.argv[2]
with open(path) as f:
    g = json.load(f)
bals, seen = [], set()
with open(bal_txt) as bf:
    for line in bf:
        line = line.split("#", 1)[0].strip()
        if "=" not in line: continue
        addr = line.split("=", 1)[0].strip()
        if addr and addr not in seen:
            seen.add(addr)
            bals.append(line)
g["app_state"]["balances"] = bals
with open(path, "w") as f:
    json.dump(g, f, indent=2)
PY

echo "[1/5] Starting real upstream Go gnoland (RPC=127.0.0.1:${UP_RPC_PORT}, P2P=127.0.0.1:${UP_P2P_PORT})..."
"$UPSTREAM_GNOLAND" start \
    -chainid "$CHAIN_ID" \
    -data-dir "$UP_DATA" \
    -genesis "$UP_DATA/genesis.json" \
    -gnoroot-dir "$CLEAN_GNOROOT" \
    -skip-genesis-sig-verification \
    -log-level info \
    >"$TMP_DIR/upstream.log" 2>&1 &
UP_PID=$!

for _ in $(seq 1 60); do
    if curl -sf "http://127.0.0.1:${UP_RPC_PORT}/status" >/dev/null 2>&1; then
        H="$(curl -sf "http://127.0.0.1:${UP_RPC_PORT}/status" | python3 -c 'import json,sys; print(int(json.load(sys.stdin)["result"]["sync_info"]["latest_block_height"]))')"
        if [[ "$H" -ge 1 ]]; then
            echo "  Upstream Go gnoland ready at height=${H}"
            break
        fi
    fi
    sleep 0.25
done

# Capture Go's block 1 hash from RPC (base64 -> hex) for exact verification against P2P BlockResponse
GO_BLK1_HASH="$(curl -sf "http://127.0.0.1:${UP_RPC_PORT}/block?height=1" | python3 -c 'import base64,json,sys; print(base64.b64decode(json.load(sys.stdin)["result"]["block_meta"]["block_id"]["hash"]).hex())')"
echo "  Upstream Go block #1 hash (via RPC): ${GO_BLK1_HASH}"

echo "[2/5] Signing bank.MsgSend (${SEND_AMT} -> ${RECV_ADDR}) offline with Pure-Aion ./bin/gnokey..."
"$AION_GNOKEY" add test1 --mnemonic "$TEST1_MNEMONIC" --home "$KEY_HOME" >/dev/null
ACC_JSON="$("$AION_GNOKEY" query account "$TEST1_ADDR" --remote "127.0.0.1:${UP_RPC_PORT}" --jsonrpc)"
ACC_NUM="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); ba=d.get("BaseAccount",d); print(ba.get("account_number","0"))' "$ACC_JSON")"
ACC_SEQ="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); ba=d.get("BaseAccount",d); print(ba.get("sequence","0"))' "$ACC_JSON")"
BEFORE_BAL="$("$AION_GNOKEY" query balance "$RECV_ADDR" --remote "127.0.0.1:${UP_RPC_PORT}" --jsonrpc 2>/dev/null || echo '""')"
SIGNED_OUT="$("$AION_GNOKEY" maketx send --key test1 --home "$KEY_HOME" --gas-wanted 2000000 --gas-fee 1000000ugnot "$CHAIN_ID" "$ACC_NUM" "$ACC_SEQ" "$RECV_ADDR" "$SEND_AMT")"
TX_B64="$(echo "$SIGNED_OUT" | sed -n 's/.*tx_b64=\([^ ]*\).*/\1/p')"
if [[ -z "$TX_B64" ]]; then
    echo "ERROR: failed to build signed tx via ./bin/gnokey: $SIGNED_OUT" >&2
    exit 1
fi
echo "  Signed offline std.Tx (account=${ACC_NUM}, seq=${ACC_SEQ}, b64_len=${#TX_B64})"

echo "[3/5] Dialing real Go gnoland over encrypted SecretConnection + MConnection TCP P2P..."
BRIDGE_LOG="$TMP_DIR/bridge.log"
"$AION_GNOLAND" p2p-bridge \
    --peer "127.0.0.1:${UP_P2P_PORT}" \
    --chain-id "$CHAIN_ID" \
    --fetch-height 1 \
    --tx-b64 "$TX_B64" \
    --hold-ms 4500 \
    >"$BRIDGE_LOG" 2>&1 &
BRIDGE_PID=$!

# Poll Go's /net_info while bridge is connected to verify real peer acceptance!
NET_INFO_OK=0
for _ in $(seq 1 30); do
    NET_JS="$(curl -sf "http://127.0.0.1:${UP_RPC_PORT}/net_info" 2>/dev/null || echo '{}')"
    N_PEERS="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(int(d.get("result",{}).get("n_peers",0)))' "$NET_JS" 2>/dev/null || echo 0)"
    if [[ "$N_PEERS" -ge 1 ]]; then
        PEER_MONIKER="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); ps=d.get("result",{}).get("peers",[]); print(ps[0].get("node_info",{}).get("moniker","") if ps else "")' "$NET_JS")"
        echo "  [OK] Upstream Go /net_info reports n_peers=${N_PEERS}, moniker=${PEER_MONIKER}"
        NET_INFO_OK=1
        break
    fi
    sleep 0.2
done

wait "$BRIDGE_PID"
BRIDGE_RC=$?
BRIDGE_PID=""
cat "$BRIDGE_LOG"

if [[ "$BRIDGE_RC" -ne 0 ]]; then
    echo "ERROR: p2p-bridge exited with code $BRIDGE_RC" >&2
    tail -n 30 "$TMP_DIR/upstream.log" >&2 || true
    exit 1
fi
if [[ "$NET_INFO_OK" -ne 1 ]]; then
    echo "ERROR: upstream Go /net_info never saw Pure-Aion peer!" >&2
    tail -n 30 "$TMP_DIR/upstream.log" >&2 || true
    exit 1
fi

echo "[4/5] Verifying encrypted P2P Handshake, Ping/Pong, and BlockResponse..."
grep -q "HANDSHAKE_OK" "$BRIDGE_LOG" || { echo "FAIL: missing HANDSHAKE_OK" >&2; exit 1; }
grep -q "TX_GOSSIP_SENT channel=0x30" "$BRIDGE_LOG" || { echo "FAIL: missing TX_GOSSIP_SENT" >&2; exit 1; }
grep -q "pong=1" "$BRIDGE_LOG" || { echo "FAIL: missing MConnection Ping/Pong" >&2; exit 1; }
grep -q "block_ok=1" "$BRIDGE_LOG" || { echo "FAIL: missing BlockchainReactor BlockResponse" >&2; exit 1; }
P2P_BLK1_HASH="$(sed -n 's/.*BLOCK_RESPONSE .*hash=\([0-9a-fA-F]*\).*/\1/p' "$BRIDGE_LOG" | head -n 1 | tr '[:upper:]' '[:lower:]')"
GO_BLK1_HASH_LC="$(echo "$GO_BLK1_HASH" | tr '[:upper:]' '[:lower:]')"
echo "  Encrypted P2P BlockResponse #1 hash: ${P2P_BLK1_HASH}"
if [[ -z "$P2P_BLK1_HASH" || "$P2P_BLK1_HASH" != "$GO_BLK1_HASH_LC" ]]; then
    echo "FAIL: BlockResponse #1 hash mismatch: P2P=${P2P_BLK1_HASH} vs Go RPC=${GO_BLK1_HASH_LC}" >&2
    exit 1
fi
echo "  [OK] Encrypted P2P BlockResponse #1 hash matches Go RPC byte-for-byte!"

echo "[5/5] Verifying Go mined Pure-Aion P2P-gossiped MempoolReactor tx (NO RPC broadcast!)..."
GOT_BAL=""
for _ in $(seq 1 20); do
    GOT_BAL="$("$AION_GNOKEY" query balance "$RECV_ADDR" --remote "127.0.0.1:${UP_RPC_PORT}" --jsonrpc 2>/dev/null || true)"
    if [[ "$GOT_BAL" != "$BEFORE_BAL" && "$GOT_BAL" == *"12345ugnot"* ]]; then
        break
    fi
    sleep 0.25
done
echo "  Recipient ${RECV_ADDR} balance before=${BEFORE_BAL} -> after=${GOT_BAL}"
if [[ "$GOT_BAL" == "$BEFORE_BAL" || "$GOT_BAL" != *"12345ugnot"* ]]; then
    echo "ERROR: Go gnoland did not mine P2P-gossiped tx! Expected +${SEND_AMT}, got: ${GOT_BAL}" >&2
    tail -n 40 "$TMP_DIR/upstream.log" >&2 || true
    exit 1
fi

echo "========================================================================="
echo "MIXED_P2P_PASS"
echo "========================================================================="
