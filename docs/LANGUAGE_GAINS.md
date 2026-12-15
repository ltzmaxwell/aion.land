# Real Language-Level Gains: Upstream `gnolang/gno` Bugs vs. Aion

> **Core thesis (stated honestly):** Re-implementing `gno.land` in [Aion](https://github.com/ltzmaxwell/aion) does **not** magically eliminate protocol design bugs, Byzantine consensus corner cases, or Gno guest-VM spec subtleties. What it **does** eliminate — by compiler and runtime construction — is a specific, recurring family of **Go host-language hazards** that have repeatedly caused consensus divergence, validator halts, silent integer wraparound, data races, and heap spikes in upstream `gnolang/gno`.

Every upstream bug, ADR, and test cited below comes directly from `gnolang/gno` (`gno.land/`, `tm2/`, `gnovm/`), paired with the exact Aion compiler/runtime mechanism in `aion` and an **explicit statement of what Aion still does not solve automatically**.

---

## 1. Non-Deterministic Map Iteration → Impossible by Language Spec

### What happened in upstream `gnolang/gno` (Go)
Go intentionally randomizes `map` iteration order on every run. In a BFT blockchain, forgetting to copy keys into a slice and sort them before iterating over any Go `map` on a consensus path produces different execution orders, different errors, or different `AppHash`es across validators:

- **`gnolang/gno#4580`** (`gno.land/pkg/sdk/vm/keeper.go`, `keeper_test.go` — `TestVMKeeper_RealmDiffIterationDeterminism`): `processStorageDeposit` iterated directly over Go's `realmDiffs` map (`map[string]int64`). When a transaction modified multiple realms and hit a deposit limit, different nodes processed realms in random order and returned **non-deterministic error messages / outcomes** across runs until manually patched with `slices.SortFunc(sortedRealm, strings.Compare)`.
- **`tm2/adr/adr-003-genesis-streaming-cache.md`**: `(*GenesisStateRef).StreamJSON` must explicitly *"Sort smallFields keys (Go map iteration is randomized; sort for byte-stability)"*.
- **`gno.land/adr/pr5485_valset_params.md`**: `ValidatorUpdates.UpdatesFrom` must manually sort output *"to give a deterministic order independent of map iteration"*.
- **`gno.land/pkg/sdk/vm/genesis.go`**: Amino refuses to support Go maps at all (*"amino doesn't support maps (for determinism)"*).
- **`gno.land/pkg/integration/testdata/stdlib_ibc_crypto_determinism.txtar`**: Documents Go map iteration in bridged crypto libraries as a recurring non-determinism source requiring restart-compare gas pinning in CI.

### What Aion gives by construction
In Aion (`SPEC.md §2.2`, implemented in `aion/src/runtime_sys.go` `AION_DEFINE_MAP` / `AION_DEFINE_MAP_I64`), `Map[K, V]` is **not** a randomly seeded hash table. It is a **Copy-on-Write, binary-search sorted array** maintained in canonical order (`aion_str_cmp` for `str`, `<` for `i64`) on every `map_set`. `map_keys(m)` **always** yields keys in total canonical sorted order across every run, machine, and insertion history.

An upstream `gnolang/gno#4580`-style bug (iterating a host `Map` without remembering a manual `slices.Sort`) **cannot be expressed in Aion**. See `test_aion_canonical_map_determinism_issue_4580` in `packages/aionland/pkg/sdk/vm/vm_test.ao`, which inserts the exact 10 upstream `#4580` realm paths in forward and reverse order and asserts byte-identical sorted `map_keys` output with zero manual sorting.

### Honest caveat
- **Algorithmic trade-off:** Aion's sorted-array `Map` has $O(\log n)$ lookup and $O(n)$ `memmove` on insert/delete instead of $O(1)$ amortized hash-map insert. For bounded maps (per-tx realm diffs, package tables, headers, params) it is cache-friendly and deterministic; for large on-chain keyspaces, `aion.land` still uses persistent Merkle IAVL+ / AVL trees ($O(\log n)$ insert + cryptographic proofs).
- **Guest GnoVM semantics:** Inside GnoVM, *guest Gno smart-contract maps* preserve Gno's own deterministic insertion-order semantics for 1:1 Gno language compatibility. Aion's sorted `Map[K, V]` protects the **host node, SDK, consensus, VM runtime, and codecs**.

---

## 2. Silent Integer Wraparound → Default Trapping Math + Compile-Time SMT Proofs

### What happened in upstream `gnolang/gno` (Go)
Go's `+`, `-`, `*` silently wrap modulo $2^{64}$ on overflow. Consensus and economic code must remember to call `tm2/pkg/overflow` (`overflow.Addp`, `overflow.Mulp`) or `math/big` at every site — missing even one creates a subtle consensus or economic vulnerability:

- **`gnolang/gno#6504` (`tm2/adr/pr6504_mediantime_positional_index.md`)**: `WeightedMedian` sorted precommit timestamps by `UnixNano()`, which **silently wrapped** for years after 2262. A single validator voting with year `2611-05-12` wrapped into the honest range, became the block median time, jumped chain time 585 years forward, and instantaneously vested every vesting schedule and expired every session.
- **`gnolang/gno#6164` (`tm2/adr/pr6164_initial_gasprice_bounds.md`)**: Unchecked `int64` components in `auth:p:initial_gasprice` overflowed during repeated `EndBlock` dynamic gas-price growth, requiring manual `big.Int` cross-products and $10^{12}$ caps.
- **`gnolang/gno#6034` (`tm2/adr/pr6034_coin_supply.md`)**: Per-account balances checked `overflow.Add`, but aggregate denom supply was unbounded — two accounts could each hold `MaxInt64` and silently overflow the sum.
- **`gnolang/gno#6176` (`tm2/adr/pr6176_bank_spendable_query.md`)**: Linear vesting calculation `amount * elapsed` silently overflows `int64` on large grants unless manually lifted into `big.Int`.

### What Aion gives by construction
1. **Default trapping arithmetic (`SPEC.md §3`):** Every `+`, `-`, `*`, and unary `-` traps on signed overflow/underflow or unsigned wraparound unless wrapping is explicitly requested. Silent wraparound (like `UnixNano` wrapping year 2611 into a valid-looking smaller integer) **cannot happen silently**.
2. **Compile-time SMT verification (`nopanic`, `requires`/`ensures`):** Across `aion.land`, **1,687 proof obligations across 43 certified packages** (`packages/gnovm`: 771, `packages/tm2`: 713 across 28 packages, `packages/aionland`: 203 across 14 packages; plus 189 in `packages/llm`) are statically proved with `status=proven unknown=0` (LIA + Z3) — covering overflow-free gas charging (`gas_charge_step`), coin conservation (`coin_transfer_conserves`), 128-bit gas-price cross-products (`mul_u64_128`), storage deposit bounds, and BFT2 quorum/lock-safety math.

### Honest caveat
- **Trap ≠ Recovery:** Turning silent wraparound into a runtime trap prevents silent state corruption, but an unguarded trap on a consensus path would still halt a validator (DoS). Eliminating the halt requires either explicit input bounds or a `nopanic` SMT proof on that path.
- **Domain specs still matter:** Subtle multi-step protocol accounting rules (e.g., `gno.land/adr/pr6504_endblock_valset_power_bound.md`, where `verifyUpdates` ignores same-delta removals) are protocol design invariants — Aion makes them statically verifiable once specified, but does not invent protocol rules on its own.

---

## 3. Ambient Non-Determinism (`time.Now`, `rand`, I/O, `debug.Stack`) → Statically Forbidden by `caps strict`

### What happened in upstream `gnolang/gno` (Go)
Go allows any package anywhere in the import graph to call `time.Now()`, `math/rand`, `os.Open`, `net.Dial`, or `runtime/debug.Stack()`. Keeping consensus and VM paths pure relies purely on code review and convention:

- **`gno.land/pkg/sdk/vm/keeper.go:1609`**: `doRecoverNoMachine` had to be carefully split from query recovery so `debug.Stack()` (non-deterministic host paths and goroutine traces) never leaks into transaction-path errors.
- **`gno.land/adr/pr6504_query_budget_and_output_cap.md`**: Wall-clock `time.Now()` deadlines had to be manually confined to `handleQueryCustom` so `.app/simulate`, `CheckTx`, and `DeliverTx` cannot observe host wall time and diverge.

### What Aion gives by construction
Under `caps strict` (`SPEC.md §6.2`), the Aion compiler **transitively rejects (`E107_CAPABILITY_MISSING`)** any call to `time_ms`, `csprng_bytes`, `file_*`, `tcp_*`, or `extern "C"` unless an explicit capability ticket is passed.

In `aion.land`, **37 of 41 package modules** enforce `caps strict` — including `packages/gnovm`, all core `packages/tm2/pkg/*` consensus/crypto/store/SDK modules, and `packages/aionland/pkg/{gnoland,sdk/vm,keyscli,upgrades,log,ugnot,gnoweb/{weburl,markdown,components,indexer}}`. Host effects are statically quarantined to thin outer shells (`tm2/pkg/storage`, `tm2/pkg/netnode`, `aionland/pkg/gnoclient`, `aionland/pkg/gnoweb`, and `apps/*`). (During Wave 3, when `gnoclient` gained live `tcp_connect` support, `aionc` immediately caught and blocked `gnoweb` at compile time because `gnoweb` declared `caps strict`.)

### Honest caveat
- `caps strict` guarantees **zero ambient host I/O** inside core state transitions. It cannot prevent a bug if the outer shell explicitly passes a bad external argument (e.g., an unvalidated local clock timestamp) into a pure function.

---

## 4. Accidental Shared-State Mutation & Data Races → Immutability, CoW, `mut` Exclusivity & `!Send`

### What happened in upstream `gnolang/gno` (Go)
Go pointers, slices, and maps are freely aliased and mutable across goroutines without compiler-enforced read/write exclusivity:

- **`gnolang/gno#6011` (`tm2/adr/pr6018_fastindex_snapshot_isolation.md`, `gno.land/pkg/gnoland/app_query_race_test.go`)**: The **`topaz-1` block 227,783 AppHash divergence incident**. A "read-only" ABCI query connection held a live writable DB handle and triggered `ensureFastIndex()` → `rebuildFastIndex()` concurrently with consensus `Commit()`, silently overwriting committed block-227773 state with stale block-224859 values.
- **`gnolang/gno#5431` (`tm2/adr/pr5431_concurrent_queries.md`)**: Enabling concurrent ABCI queries immediately surfaced four Go data races: an unsynchronized `app.checkState` pointer swap, unversioned `dbadapter` torn reads, torn multi-write commits, and a fatal `concurrent map read and map write` crash on `VMKeeper.gnoStore.cacheNodes`.
- **`tm2/pkg/iavl/mutable_tree_test.go:63`**: Dedicated Go regression documenting `fatal error: concurrent map iteration and map write`.

### What Aion gives by construction
- **Immutability by default (`:=` vs `var`, explicit `mut` parameters):** A function taking `app Ref[GnoLandApp]` without `mut` cannot mutate fields or invoke `mut` writers (`E103_IMMUTABLE_MUT`).
- **Perceus Copy-on-Write (`[]T` and `Map[K, V]`):** Passing a slice or map to a read-only query shares backing memory in $O(1)$ (`rc_inc`) and automatically copies on write if mutated — a query view cannot corrupt a live map.
- **Static & runtime aliasing/concurrency safety (`SPEC.md §5`):** Overlapping mutable borrows in a call are rejected at compile time (`E102_MUT_ALIAS`); `Ref[T]` enforces runtime exclusivity (`borrow_state`); and `Ref[T]` / mutable-capturing closures are statically `!Send`, forbidding unsynchronized cross-thread sharing of mutable state (forcing explicit `Mutex[T]`, `Chan[T]`, or immutable value snapshots).

### Honest caveat
- Today, `apps/gnoland/main.ao` runs a single-threaded P2P/RPC event loop — which naturally avoids intra-process data races, but trades off multi-core concurrent RPC query throughput compared to Go's goroutine-per-connection server.
- Even with multi-threaded Aion RPC workers (where `!Send` statically blocks `checkState`/`cacheNodes`-style in-memory races), **on-disk** snapshot isolation against external files/DB handles still requires an explicit MVCC/snapshot architecture.

---

## 5. Boundary Panics, Sentinel Collisions & Contract Verification → `nopanic` Kernels + On-Chain `gnoprove`

### What happened in upstream `gnolang/gno` (Go)
- **`gnolang/gno` commit `acd01fa29` (`tm2/adr/acd01fa29_multisig_key_structure_bounds.md`)**: `amino.MustUnmarshal` panicked on 4 bytes of `0xff`, and `PubKeyMultisigThreshold.VerifyBytes` panicked with `index out of range [2] with length 2` when given 3 set bits and 2 signatures.
- **`gnolang/gno` commit `acd01fa29` (`tm2/adr/acd01fa29_bitarray_render_bound.md`)**: Unbounded `Bits` varint caused `BitArray` rendering to walk past `len(Elems)`.
- **`gnolang/gno#6504` (`tm2/adr/pr6504_mediantime_positional_index.md`)**: Unchecked `validators.GetByIndex(vote.ValidatorIndex)` returned `nil` on an out-of-range unauthenticated index, causing a nil-pointer dereference in `ValidateBlock` that halted **every honest validator at the same height**.
- **`gnolang/gno` commit `acd01fa29` (`tm2/adr/acd01fa29_merkle_proof_nil_root.md`)**: `ComputeRootHash()` returned `nil` on error and `bytes.Equal(nil, []byte{}) == true`, making invalid Merkle proofs verify as `true` against an empty root.

### What Aion gives by construction
- **`nopanic` verified safety kernels:** Wire-length caps, varint/frame bounds, `BitArray` index guards, Merkle leaf bounds, BFT2 vote/quorum/lock-safety checks, and `gnoweb` URL/nesting guards are statically proved panic-free (`nopanic`, `unknown=0`).
- **On-chain `gnoprove` smart-contract verification:** Beyond host safety, `aion.land`'s `VMKeeper` runs static `@requires`/`@ensures` verification on `MsgAddPackage` (and live via `POST /vm/verify` in Playground), rejecting mathematically broken contracts before deployment and attaching cryptographic `cert_hash` badges to proven realms.

### Honest caveat
- `nopanic` + SMT proofs in `aion.land` cover the **1,687 safety-kernel obligations**, not every line of the Gno parser, VM interpreter, or HTTP glue. Aion's `Ref[T]` is still nullable outside proved kernels, so nil checks in general application code rely on explicit `is_nil(...)` guards and testing, not a non-null type system.

---

## 6. Zero-GC Deterministic Ownership (`0 leaks`) vs. Go GC Heap Spikes

### What happened in upstream `gnolang/gno` (Go)
- **`gnolang/gno#6488` (`tm2/adr/pr6488_merkle_root_no_alloc.md`)**: Hashing a single 8 MB block of 4M empty transactions allocated **1,190 MB across 24M GC heap objects**, requiring a manual stack-buffer rewrite audited with `go build -gcflags=-m`.
- **`gnolang/gno#6504` (`gno.land/adr/pr6504_query_budget_and_output_cap.md`)**: Uncapped VM query rendering expanded shared references into **1.5 GB+** of heap allocations under Go's GC.

### Measured Side-by-Side Footprint (Apple Silicon macOS, same machine)

Measured directly against real upstream Go binaries (`gnolang/gno` HEAD) and Pure-Aion `./bin/*` binaries:

| Metric | Upstream Go (`gnolang/gno`) | Pure-Aion (`aion.land`) | Ratio |
|---|---:|---:|---:|
| `gnoland` binary size | 56 MB | **6.1 MB** | **9.2× smaller** |
| `gnokey` binary size | 38 MB | **997 KB** | **39× smaller** |
| `gnoweb` binary size | — | **5.2 MB** | — |
| Cold boot to `/status` (empty genesis) | 0.899 s | **0.068 s** | **13× faster** |
| Resident RSS (empty genesis) | 327.8 MB | **2.6 MB** | **126× smaller** |
| Resident RSS (10-realm genesis / 4-node live cluster) | — | **7.7–10 MB / validator** | Zero GC pauses |
| Memory leak gate across all 43 packages | N/A (tracing GC) | **`0 leaks` enforced in CI** | Deterministic drop |

### Honest breakdown of the RSS difference
Do **not** attribute the entire `327.8 MB → 2.6 MB` difference solely to "Aion vs. Go GC":
- **Real Aion language gains:** Zero-GC Perceus reference counting frees allocations immediately at scope exit (no `GOGC=100` ~2× live-heap multiplier, no stop-the-world mark/sweep pauses during BFT2 rounds), and the C11 runtime adds kilobytes rather than a Go runtime + reflection metadata.
- **Architectural differences that also contribute:** Upstream Go `gnoland` initializes PebbleDB LSM memtables/block caches and pre-loads/parses the on-disk `gnovm/stdlibs` AST directory at boot, whereas `aion.land`'s current `DiskKV`/`DiskBlockStore` is a leaner append/snapshot store with embedded stdlib dispatch. Under multi-gigabyte mainnet state with LSM caching, `aion.land`'s RSS would rise accordingly — while still avoiding GC headroom and pause jitter.

---

## 7. What Aion Does *Not* Automatically Solve (Honest Limits)

To keep this evaluation grounded, here are major upstream `gnolang/gno` bug classes where Aion provides **no automatic silver bullet**:

1. **Byzantine Consensus & Protocol Logic:** Equivocating `PartSetHeader` cuts (`tm2/adr/pr6504_byz_proposer_parts_header_halt.md`), `valset:current` dry-run vs. consensus apply rules (`gno.land/adr/pr6504_endblock_valset_power_bound.md`), or peer simultaneous-open semantics (`tm2/adr/pr6305_p2p_simultaneous_open.md`) are protocol-level state-machine problems. Deterministic simulation (`apps/tm2-sim`, `apps/tm2-chaos`) helps catch them, not the host type system alone.
2. **Cryptographic & Wire-Encoding Subtlety:** Ed25519 small-order public keys (`pr6504_ed25519_small_order_keys.md`), canonical Amino encoding (`pr6406_canonical_tx_enforcement.md`), and `SIGN_LEDGER` JSON formatting require exact domain engineering and cross-client differential testing (`scripts/diff_testbed.sh`, `scripts/mixed_p2p_test.sh`).
3. **1:1 Gno Guest-Language Compatibility:** Re-implementing GnoVM in another language inevitably requires closing subtle Go/Gno runtime details (e.g., `make(url.Values)`, single-pass `time.Format`, `chain.Coin` struct copy metadata, PR `#6580` interrealm v3). Passing 52/52 unmodified upstream packages and 46/46 `interrealm_6580_v3` came from disciplined differential testing against upstream, not magic.

---

## 8. Honest 1:1 Parity Status (Post-Waves 1–4)

| Subsystem | Verified 1:1 Parity | Honest Remaining Differences |
|---|---|---|
| **GnoVM & Upstream Realms** | `interrealm_6580_v3` 46/46, `core_run` 19/19, **52/52** unmodified upstream production packages & realms (`boards2/v0`, `wugnot`, `coins`, `blog`, `events`, `home`, `gov/dao/*/v0`, `grc20reg/v0`, `sys/users`) deployed, executed, and rendered | Specialized Go-bridged IBC natives (`crypto/bn254`, `crypto/modexp`) and obscure stdlib edge cases not yet mirrored 1:1 |
| **TM2 P2P, Consensus & Crypto** | Live mixed Go ↔ Pure-Aion encrypted TCP P2P (`MIXED_P2P_PASS`: X25519 + HKDF-SHA256 + ChaCha20-Poly1305 + Ed25519 + `NodeInfo` `VersionSet` + `Ping/Pong` + `DiscoveryReactor` `0x50` + `BlockchainReactor` `0x40` + `MempoolReactor` `0x30` tx mined by Go); 4-node chaos failover/halt/WAL/fast-sync; `ProposalPOL` polka-unlock & `EvidencePool` | `apps/gnoland/main.ao` runs a single-threaded event loop; full asynchronous multi-peer `ConsensusReactor` vote-gossip against live Go validators (beyond `p2p-bridge` + `Mempool`/`BlockSync`/`Discovery`) is the next milestone |
| **Node Ops, `gnokey`, `gnoclient`, ABCI VM** | Disk `config`, disk `secrets init/get/verify`, `--genesis` + `--genesis-txs`, Prometheus `/metrics`, `EndBlocker` (`GasPriceKeeper`, valset, `pkg/upgrades`, `EvidencePool`), full `gnokey` (`generate`/`add`/`export`/`import`/`delete`/`sign`/`verify`/`broadcast`/`--pkgdir`/repeatable `--arg`/`maketx run`), live HTTP JSON-RPC 2.0 `gnoclient`, all 14 ABCI VM queries | No PebbleDB/bptree fast-index LSM backend yet (`DiskKV`/`DiskBlockStore` + IAVL); no hardware Ledger USB HID transport |
| **`gnoweb`** | `<gno-form>` `POST` → `303 See Other`, `<gno-foreign>` anti-phishing sandbox, `<gno-frame>`/`<gno-button>`/`<gno-icon>`, `@mention`, ordered/task lists, syntax highlighting, prefilled `$help` wallet-first CLI + `gnoconnect`/Adena meta, `--dev-mode` lockout, `/u/<username>` via `r/sys/users`, LRU cache + `ETag`/`304`, per-request CSP nonces + security headers | No IPFS gateway proxy, PR preview middleware, or upstream client-side JS bundle parity beyond core views |
