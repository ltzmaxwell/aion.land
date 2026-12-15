# Why `aion.land`?

`aion.land` is an independent, pure-[Aion](https://github.com/ltzmaxwell/aion) implementation of the complete **gno.land** stack — GnoVM, Tendermint2 BFT2, ABCI SDK, `gnoland`, `gnokey`, and `gnoweb`.

It was built for **three interlocking reasons**:

1. **To battle-test and verify the Aion language at full L1 systems scale**
2. **To unlock concrete engineering and security gains enabled by Aion**
3. **To serve as an independent second-client testbed for `gno.land` and GnoVM**

---

## 1. Verifying the Aion Language on a Real-World L1 Stack

Toy benchmarks cannot expose compiler, ownership, or verifier gaps the way a full blockchain stack does. Implementing all of `gno.land` in pure Aion exercises every layer of the language and toolchain simultaneously:

- **Compiler & Aliasing Discipline:** Tens of thousands of lines spanning a full Gno parser/typechecker/VM, secp256k1/Ed25519/X25519/ChaCha20-Poly1305/HKDF-SHA256/BIP-39/BIP-32/SHA-512/RIPEMD-160 cryptography, Proto3/Amino codecs, persistent Merkle IAVL+ trees, BFT2 consensus, encrypted TM2 TCP P2P, HTTP/JSON-RPC 2.0, RFC 6455 WebSocket, and a Markdown/HTML web portal — all compiled cleanly under strict mutability and borrow/aliasing checks (`E102_MUT_ALIAS`, `E103_IMMUTABLE_MUT`).
- **Zero-GC Memory Safety at Scale:** Every package test suite (`gnovm`, `tm2`, `aionland`) is gated on `0 leaks` under deterministic Perceus RC ownership/drop semantics without a tracing garbage collector.
- **Compositional Formal Verification:** **1,687 proof obligations across 43 certified packages** (`packages/gnovm`: 771, `packages/tm2`: 713 across 28 packages, `packages/aionland`: 203 across 14 packages; plus 189 in `packages/llm`) emit dependency-pinned certificates (`--emit-cert`) with `status=proven unknown=0` (builtin LIA + Z3 SMT) and lower cleanly through `emit-gno`.
- **Strict Capability Isolation (`caps strict`):** **37 of 41** package modules statically forbid ambient I/O, clock, and RNG calls (`E107_CAPABILITY_MISSING`), confining all host effects to thin outer daemon/client shells (`tm2/pkg/storage`, `tm2/pkg/netnode`, `aionland/pkg/gnoclient`, `aionland/pkg/gnoweb`, `apps/*`).

---

## 2. Real Language-Level Gains (Backed by Upstream `gnolang/gno` History)

Re-implementing `gno.land` in Aion is not just a translation exercise — it eliminates entire classes of real bugs documented in upstream `gnolang/gno` ADRs and regression tests (see [`docs/LANGUAGE_GAINS.md`](LANGUAGE_GAINS.md) for the full, honest breakdown including caveats and non-goals):

| Upstream `gnolang/gno` Hazard (Go) | Real Upstream Reference | What Aion Enforces by Construction |
|---|---|---|
| **Randomized Map Iteration** | `gnolang/gno#4580` (`processStorageDeposit`), `adr-003`, `pr5485` | Aion `Map[K, V]` (`SPEC.md §2.2`) is a canonical sorted array (`map_keys` is always canonically sorted); unsorted-map consensus divergence cannot be written in host code. |
| **Silent `int64` Wraparound** | `pr6504` (`UnixNano` year-2611 jump), `pr6164` (gas price), `pr6034` (supply), `pr6176` (vesting) | Default trapping `+`/`-`/`*` (`SPEC.md §3`) prevents silent wraparound, backed by 1,687 SMT-proved `nopanic`/contract obligations (`unknown=0`). |
| **Ambient Non-Determinism** | `vm/keeper.go:1609` (`debug.Stack`), `pr6504` (wall-clock deadlines) | `caps strict` (`E107_CAPABILITY_MISSING`) statically bans `time_ms`, `csprng_bytes`, disk, and TCP inside consensus/VM/store/crypto cores. |
| **Shared-State Mutation & Races** | `gnolang/gno#6011` (`topaz-1` AppHash fork), `pr5431` (`checkState`/`cacheNodes` races) | Immutability-by-default, CoW `[]T`/`Map[K,V]`, `mut` exclusivity (`E102_MUT_ALIAS`), and `!Send` confinement on `Ref[T]`. |
| **Zero-GC Footprint & Latency** | `pr6488` (1,190 MB / 24M allocs on 4M empty txs), `pr6504` (1.5 GB query expansion) | Native C11 binaries (**6.1 MB** `gnoland`, **997 KB** `gnokey` vs. 56 MB / 38 MB Go), **0.068 s** cold boot, **2.6–7.7 MB** RSS (9–10 MB per validator under 4-node load, zero GC pauses; see honest PebbleDB/stdlib breakdown in [`LANGUAGE_GAINS.md`](LANGUAGE_GAINS.md)). |
| **On-Chain `gnoprove` & Chaos Sim** | Beyond upstream | Static `@requires`/`@ensures` contract verification on `MsgAddPackage`, deterministic 4-validator BFT2 fault shrinker (`apps/tm2-chaos`), and verifiable AI fraud-proof precompile (`r/aion/ai_judge`, `r/aion/predict`). |

---

## 3. An Independent Testbed & Second Client for `gno.land`

Healthy Layer-1 ecosystems benefit enormously from independent implementations and fast local testbeds:

- **Live Encrypted Mixed Go ↔ Pure-Aion P2P & Wire Interop:** `aion.land` speaks real upstream X25519 + HKDF-SHA256 + ChaCha20-Poly1305 `SecretConnection`, `NodeInfo` (`VersionSet`), `MConnection` (`Ping`/`Pong`), `DiscoveryReactor` (`0x50`), `BlockchainReactor` (`0x40`), `MempoolReactor` (`0x30 /tm.TxMessage`), secp256k1 BIP-39/BIP-32, Amino `std.Tx` + `SignDoc`, JSON-RPC 2.0 + RFC 6455 `/websocket`, and all 14 ABCI VM queries. Verified live by [`scripts/diff_testbed.sh`](../scripts/diff_testbed.sh) (`DIFF_TESTBED_PASS`) and [`scripts/mixed_p2p_test.sh`](../scripts/mixed_p2p_test.sh) (`MIXED_P2P_PASS`, where real Go `gnoland` mines a Pure-Aion-signed tx gossiped strictly over encrypted TCP P2P).
- **52/52 Unmodified Upstream Production Realms & Packages:** Unmodified production packages from `gnolang/gno/examples/gno.land` — including `r/gnoland/boards2/v0`, `r/gnoland/wugnot`, `r/gnoland/coins` (with `<gno-form>` `POST` → `303 See Other`), `r/gnoland/blog`, `r/devrels/events`, `r/gnoland/home`, `r/gov/dao/{memberstore,treasury,impl,loader}/v0`, `r/nt/grc20reg/v0`, and `r/sys/users` — deploy, execute, and render live through `aion.land`'s `gnoland` and `gnoweb`.
- **Cross-Implementation Differential Testing:** Running the GnoVM conformance corpus (`master` + `#6344` + `#6495` + `#6580` — 46/46 `interrealm_6580_v3`, 19/19 `core_run`), unmodified upstream realms, and dual-node differential tx replay against real Go `gnoland` continuously surfaces real VM and protocol edge cases.
- **One-Command 4-Node Live Testchain:** `bash scripts/testchain.sh up` boots 4 real BFT2 validator processes (~9–10 MB RSS each) with persistent `priv_validator_state.json`, WAL replay, proposer-failover chaos (`chaos`), TPS benchmarking (`bench`), and an interactive `gnoweb` explorer + playground in seconds on a laptop.
