# aion.land

A pure, zero-GC, capability-isolated, formally verified implementation of the **gno.land** blockchain stack (GnoVM + Tendermint2 BFT2 + `gnoland` / `gnoweb` / `gnokey`), written in [Aion](https://github.com/ltzmaxwell/aion).

> **Attribution:** `aion.land` is built on and derived from [**gno.land**](https://gno.land) (`gnolang/gno`). It preserves upstream license compatibility, including the GNO Network General Public License (GNGL) Strong Attribution terms.

## Why `aion.land`?

1. **Real-World Verification of the Aion Language** — Proves [Aion](https://github.com/ltzmaxwell/aion) at full L1 systems scale: zero-GC memory safety (`0 leaks`), strict capability isolation (`caps strict`), borrow/aliasing discipline, and compositional SMT proofs (`status=proven unknown=0`) across VM, crypto, IAVL+, BFT2, RPC, WebSocket, and web rendering.
2. **Extra Engineering & Security Gains** — ~12 MB RSS native validator binaries with zero GC pauses, compile-time SMT-proved safety kernels, on-chain `gnoprove` contract verification on `MsgAddPackage`, deterministic BFT2 chaos simulation + auto-shrinking, and a native verifiable AI fraud-proof precompile.
3. **Independent Second-Client Testbed for `gno.land`** — Wire-compatible with unmodified upstream Go `gnokey` (secp256k1, Amino `SignDoc`, JSON-RPC 2.0, `/websocket`, `.app/simulate`, `/tm.Event`) and executes unmodified upstream `examples/gno.land` packages (`r/demo/counter`, `p/nt/ownable/v0`, `p/nt/avl/v0`), enabling differential testing and fast 4-node local experimentation.

See [`docs/WHY_AION_LAND.md`](docs/WHY_AION_LAND.md) for the full rationale and design overview.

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

# Full TM2 & aion.land verification gates
make tm2-verify
make aionland-verify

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
