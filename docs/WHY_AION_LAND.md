# Why `aion.land`?

`aion.land` is an independent, pure-[Aion](https://github.com/ltzmaxwell/aion) implementation of the complete **gno.land** stack — GnoVM, Tendermint2 BFT2, ABCI SDK, `gnoland`, `gnokey`, and `gnoweb`.

It was built for **three interlocking reasons**:

1. **To battle-test and verify the Aion language at full L1 systems scale**
2. **To unlock concrete engineering and security gains enabled by Aion**
3. **To serve as an independent second-client testbed for `gno.land` and GnoVM**

---

## 1. Verifying the Aion Language on a Real-World L1 Stack

Toy benchmarks cannot expose compiler, ownership, or verifier gaps the way a full blockchain stack does. Implementing all of `gno.land` in pure Aion exercises every layer of the language and toolchain simultaneously:

- **Compiler & Aliasing Discipline:** Tens of thousands of lines spanning a full Gno parser/typechecker/VM, secp256k1/Ed25519/BIP-39/BIP-32/SHA-512/RIPEMD-160 cryptography, Proto3/Amino codecs, persistent Merkle IAVL+ trees, BFT2 consensus, HTTP/JSON-RPC 2.0, RFC 6455 WebSocket, and a Markdown/HTML web portal — all compiled cleanly under strict mutability and borrow/aliasing checks (`E102_MUT_ALIAS`).
- **Zero-GC Memory Safety at Scale:** Every package test suite (`gnovm`, `tm2`, `aionland`) is gated on `0 leaks` under deterministic ownership/drop semantics without a tracing garbage collector.
- **Compositional Formal Verification:** Every core package emits a verified dependency certificate (`--emit-cert`) proving `status=proven unknown=0` (builtin LIA + Z3 SMT) and lowers cleanly through `emit-gno`, validating Aion's compositional proof pipeline end-to-end.
- **Strict Capability Isolation (`caps strict`):** Core state-transition, VM, consensus, and cryptographic packages are statically checked to hold zero ambient I/O capabilities (no hidden disk, network, or clock access), isolating all host effects to thin daemon shells (`packages/tm2/pkg/storage`, `packages/tm2/pkg/netnode`, `apps/*`).

---

## 2. Extra Gains Beyond a 1:1 Port

Re-implementing `gno.land` in Aion is not just a translation exercise — it delivers capabilities that are difficult or impossible to retrofit onto a GC'd runtime:

| Capability | What `aion.land` Adds |
|---|---|
| **Zero-GC Determinism & Footprint** | Native C11 binaries with ~12 MB RSS per validator node and zero GC stop-the-world pauses during BFT2 voting rounds or VM execution. |
| **Compile-Time Proven Safety Kernels** | Overflow-free gas accounting, storage deposit conservation, BFT2 quorum & anti-double-sign `(H, R, S)` bounds, Amino wire-length guards, and `gnoweb` XSS/URL guards are SMT-proved (`nopanic`, `unknown=0`). |
| **On-Chain `gnoprove` Contract Verification** | `VMKeeper` runs static `@requires` / `@ensures` verification (`gnoprove`) directly on `MsgAddPackage` (and live via `POST /vm/verify` in the Playground), rejecting mathematically broken realms before deployment and attaching proof `cert_hash` badges to verified realms. |
| **Capability-Isolated Core** | Consensus and VM state machines are pure deterministic functions by compiler enforcement — host I/O cannot leak into state transitions. |
| **Deterministic BFT2 Chaos & Fault Shrinking** | Built-in 4-validator deterministic simulator (`apps/tm2-sim`, `apps/tm2-chaos`) that fuzzes partitions, drops, and crash/restart faults across hundreds of seeds and automatically shrinks counterexamples. |
| **Native Verifiable AI Precompile** | Deterministic Transformer inference with Ed25519 receipts and 1-layer bisection fraud proofs powering live on-chain AI adjudication realms (`r/aion/ai_judge`, `r/aion/predict`). |

---

## 3. An Independent Testbed & Second Client for `gno.land`

Healthy Layer-1 ecosystems benefit enormously from independent implementations and fast local testbeds:

- **Drop-In Upstream Wire Interoperability:** `aion.land`'s `gnoland` speaks upstream Amino `std.Tx`, secp256k1 BIP-39/BIP-32 (`m/44'/118'/0'/0/0`), canonical sorted Amino JSON `SignDoc` (`SIGN_LEDGER` & `SIGN_LEGACY`), JSON-RPC 2.0 + RFC 6455 `/websocket`, and ABCI queries (`.app/simulate`, `auth/gasprice`, `auth/accounts/*`, `bank/balances/*`, `vm/*`, `/tm.Event`). Unmodified upstream Go `gnokey` can query, simulate, send, deploy, and call directly against `aion.land`.
- **Unmodified Upstream Realm Execution:** Real unmodified packages from `gnolang/gno/examples/gno.land` (such as `r/demo/counter`, `p/nt/ownable/v0`, and `p/nt/avl/v0`) deploy and run directly on `aion.land` with live `ExecContext`, crossing frames (`cur.IsCurrent()`, `cur.Previous().Address()`), `address` methods, `banker.Banker`, and ABCI `chain.Emit` events.
- **Cross-Implementation Differential Testing:** Running the GnoVM conformance corpus (`master` + `#6344` + `#6495` + `#6580`), real upstream realms, and adversarial audits across two completely independent codebases surfaces subtle edge cases in VM semantics, fee/nonce checkpointing, consensus state persistence, and RPC schemas.
- **One-Command 4-Node Live Testchain:** `bash scripts/testchain.sh up` boots 4 real BFT2 validator processes with persistent `priv_validator_state.json`, WAL replay, proposer-failover chaos (`chaos`), TPS benchmarking (`bench`), and an interactive `gnoweb` explorer + playground in seconds on a laptop.
