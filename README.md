# aion.land

A pure, zero-GC, capability-isolated, formally verified implementation of the **gno.land** blockchain stack (GnoVM + Tendermint2 BFT2 + `gnoland` / `gnoweb` / `gnokey`), written in [Aion](https://github.com/ltzmaxwell/aion).

> **Attribution:** `aion.land` is built on and derived from [**gno.land**](https://gno.land) (`gnolang/gno`). It preserves upstream license compatibility, including the GNO Network General Public License (GNGL) Strong Attribution terms.

## Why `aion.land`?

1. **Real-World Verification of the Aion Language** — Proves [Aion](https://github.com/ltzmaxwell/aion) at full L1 systems scale: zero-GC memory safety (`0 leaks`), strict capability isolation (`caps strict` on 38/42 package modules), borrow/aliasing + `!Send` thread-safety discipline, and **1,724 compositional SMT proof obligations** (`status=proven unknown=0`) across 44 certified packages (including byte-exact `tm2/pkg/bptree` B+32 Merkle store).
2. **Concrete Language-Level Gains (Backed by Upstream `gnolang/gno` History)** — Eliminates recurring Go-host bug classes by construction: canonical sorted `Map[K, V]` (`gnolang/gno#4580` map-order divergence impossible in host code), default trapping integer math + SMT proofs (`#6504`/`#6164`/`#6034`/`#6176`), transitive `caps strict` banning ambient clock/RNG/I/O, CoW + `mut` exclusivity + `!Send` snapshot-isolated 4-thread RPC (`#6011`/`#5431`: **4.0k–5.6k req/s**, 0 errors at **5.7–8.9 MB RSS** vs. Go's 339–385 MB under 50 concurrent clients), indexed compacting persistent storage (`blocks.idx` 0ms cold reopen, 10k accounts + 500 blocks at **10.5–10.6 MB** peak RSS), on-chain `gnoprove` contract verification, and deterministic BFT2 chaos shrinking.
3. **Independent Second-Client Testbed for `gno.land`** — Passes **live mixed Go ↔ Pure-Aion BFT2 consensus in both 2-validator 50/50 (`scripts/mixed_consensus_test.sh`: `MIXED_CONSENSUS_PASS`) and 4-validator 2-Go + 2-Pure-Aion (`scripts/mixed_4node_consensus_test.sh`: `MIXED_4NODE_CONSENSUS_PASS`)**, bidirectional Go differential testing (`scripts/diff_testbed.sh`), encrypted TCP P2P interop (`scripts/mixed_p2p_test.sh`), byte-for-byte `tm2/pkg/bptree` + `RootMultiStore` parity, **52/52 unmodified upstream production packages & realms**, pure-Aion `crypto/keccak256`, `crypto/modexp` (EIP-198/7823), and `encoding/json` struct-tag reflection, backed by automated GitHub Actions CI (`.github/workflows/ci.yml`).

See [`docs/WHY_AION_LAND.md`](docs/WHY_AION_LAND.md) for the rationale and [`docs/LANGUAGE_GAINS.md`](docs/LANGUAGE_GAINS.md) for the primary-source audit of upstream `gnolang/gno` bugs vs. Aion's guarantees (including honest caveats and remaining 1:1 differences).

## Components

- **`packages/gnovm/`** — Pure zero-GC, `caps strict` GnoVM (`master` + `#6344` + `#6495` + `#6580` + embedded `gnoprove` prover) and its conformance test corpus (`packages/gnovm/tests/`). See [`CONFORMANCE.md`](CONFORMANCE.md).
- **`packages/tm2/`** — Pure-Aion Tendermint2 BFT2 consensus, Amino/Ed25519/WAL, IAVL store, ABCI, mempool, P2P, and RPC (**Apache-2.0**, matching upstream `gnolang/gno/tm2/LICENSE`).
- **`packages/aionland/`** — Pure-Aion `gno.land` chain SDK, `gnoland` daemon core, `gnoweb` server-side HTML/Markdown renderer, `gnoclient`, and `keyscli`.
- **`packages/aionvm/`** — Lightweight deterministic VM package with O(1) persistent AVL rollback.
- **`apps/`** — Standalone capability-isolated native binaries:
  - `apps/gnovm-runner/` (`./bin/gnovm` — `run`, `check`, `prove`)
  - `apps/gnoland/` (`./bin/gnoland` — multi-validator BFT2 daemon + JSON-RPC + `/vm/verify`)
  - `apps/gnoweb/` (`./bin/gnoweb` — web renderer + explorer + playground)
  - `apps/gnokey/` & `apps/aionkey/` — key & transaction CLI
  - `apps/tm2-sim/` & `apps/tm2-chaos/` — deterministic 4-validator BFT2 chaos simulator & fault shrinker

## Quick Start

Requires Go 1.22+, a C11 compiler (`clang`, `cc`, or `gcc`), and the [`aion`](https://github.com/ltzmaxwell/aion) compiler checked out alongside `aion.land` (default: `../aion`, override via `AION_ROOT=/path/to/aion`):

```bash
# Clone & build the aionc compiler (once)
git clone https://github.com/ltzmaxwell/aion.git ../aion
make -C ../aion build

# Build certified pure-Aion GnoVM (./bin/gnovm)
make gnovm

# Run or formally prove a Gno realm/package
./bin/gnovm run   packages/gnovm/tests/gnoprove/verified_vault.gno
./bin/gnovm prove packages/gnovm/tests/gnoprove/verified_vault.gno
./bin/gnovm prove packages/gnovm/tests/gnoprove/buggy_vault.gno

# Run the GnoVM conformance test suite (or filter by name)
make gnovm-test FILTER=zrealm_ctw_
make gnovm-test FILTER=v3_ VERBOSE=1

# Run deterministic 4-validator BFT2 chaos simulation (200 seeds)
make tm2-sim

# Verify the auto-shrinker catches an injected BFT quorum bug
make tm2-sim-bug

# Full TM2, aion.land, & unified upstream drift gates
make tm2-verify
make aionland-verify
bash scripts/ci_drift_gate.sh            # Runs ALL 10 gates end-to-end (GnoVM, TM2 incl. bptree, Aion.land, live Go diff/P2P/2-node & 4-node consensus, benchmarks, 4-node testchain)
bash scripts/mixed_consensus_test.sh     # Live 2-validator Go + Pure-Aion 50/50 BFT2 consensus co-validation
bash scripts/mixed_4node_consensus_test.sh # Live 4-validator (2 Go + 2 Pure-Aion) BFT2 consensus + failover/halt/recovery
bash scripts/bench_concurrent.sh         # Live 50-client concurrent RPC benchmark vs. Go
bash scripts/bench_storage_scale.sh      # 10,000-account + 500-block indexed compacting storage scale benchmark

# Boot a live 4-node BFT2 testchain + gnoweb explorer/playground (http://127.0.0.1:8888)
bash scripts/testchain.sh up
bash scripts/testchain.sh demo    # Realms + gnoprove reject/accept demo
bash scripts/testchain.sh chaos   # Proposer-kill failover + Fast-Sync test
bash scripts/testchain.sh down
```

## Licensing

This repository strictly conforms to upstream [`gnolang/gno`](https://github.com/gnolang/gno) licensing:

- **Root & `gnovm` / `aionland` / `aionvm` / `apps/`:** Licensed under the **GNO Network General Public License (GNGL)** — see [`LICENSE.md`](LICENSE.md). Any public network deployment or web interface built from this work must preserve the Strong Attribution notice linking back to [https://gno.land](https://gno.land).
- **`packages/tm2/`:** Licensed under the **Apache License 2.0** — see [`packages/tm2/LICENSE`](packages/tm2/LICENSE).
- **`packages/gnovm/tests/gocorpus/`:** Conformance test corpus originating from the Go project (BSD 3-Clause License), mirrored via upstream `gnolang/gno`.
