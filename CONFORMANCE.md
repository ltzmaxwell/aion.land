# Aion Conformance & Verification Report (`v0.8.0-dev`)

Generated from `eval/ledger_manifest.json`, `./bin/gnovm`, and `../aion/bin/aionc` (`aion-lia-smt-v2`).
Every number below is measured directly against the **FULL** upstream test suite (`3,251` non-extern GnoVM filetests + `1,229` upstream-Clean `#6344` Go corpus files = `4,480` files) under strict multi-section oracles (`// Output:`, full multi-line `// Error:`, `// TypeCheckError:`, `// Realm:`, `// Gas:`, `// Stacktrace:`).

## 1. Full-Denominator Upstream GnoVM / Go Conformance Ledger (`4,480` Files)

- **Total tracked upstream files:** `4480` (`3251` all non-extern `gnovm/tests/files/**/*.gno` + `1229` upstream-Clean `#6344` `gocorpus` out of `2,500` total; `1,205` upstream `Unsupported`, `52` `KnownIssue`, `14` `KnownDivergence`; every file SHA-256 pinned)
- **Clean (strict multi-section match, `0` Perceus RC leaks, `0` OOG fakes):** `4023 / 4480` (`89.8%`)
  - All upstream GnoVM filetests (`3,251` non-extern): `2831 / 3251` (`87.1%`)
  - Upstream-Clean `#6344` Go corpus (`1,229`): `1192 / 1229` (`97.0%`)
- **KnownIssue (explicitly tracked, never hidden):** `457 / 4480` (`10.2%`)
- **PR `#6495` + PR `#6580` Interrealm Security Suite (under strict `TypeCheckError`):** **`226 / 226` (`100.0%`)**
- **Strict consensus oracle status:** `// TypeCheckError:` `558/688`, `// Gas:` `0/47`, `// Realm:` `0/66`, `// Stacktrace:` `18/30`
- **Two-sided ledger drift:** `0` (`python3 eval/ledger.py --self-test --verify --runner ./bin/gnovm`, `13/13` canaries; requires upstream `gnolang/gno` `88512d7` helper packages auto-detected at `.upstream_gno`, `../upstream_gno`, or `../aion/.upstream_gno`, or via `--gnoroot`)

| Bucket | Clean | Total | Rate | Honest Notes |
| :--- | ---: | ---: | ---: | :--- |
| `core_run` | 19 | 19 | 100.0% | Core `a0..a19` GnoVM runtime filetests |
| `gnovm_assign_unnamed` | 92 | 94 | 97.9% | Upstream `assign_unnamed_type/*.gno` untyped/unnamed assignability matrix |
| `gnovm_gas` | 1 | 48 | 2.1% | Upstream `gas/*.gno` exact consensus gas-schedule tests (`// Gas:`) |
| `gnovm_recover_misc` | 7 | 9 | 77.8% | Upstream `recover/`, `revive/`, `exploit/`, `govdao/` tests |
| `gnovm_storage` | 3 | 12 | 25.0% | Upstream `storage/*.gno` Amino/store persistence tests (`// Realm:`) |
| `gnovm_top_general` | 1508 | 1751 | 86.1% | All remaining top-level upstream `gnovm/tests/files/*.gno` tests |
| `gnovm_types` | 465 | 483 | 96.3% | Upstream `types/*.gno` type-system & typechecker tests |
| `gocorpus_6344_compile` | 363 | 363 | 100.0% | Go/Gno #6344 valid compile checks (`--check-only`) |
| `gocorpus_6344_errorcheck` | 407 | 439 | 92.7% | Go/Gno #6344 line-accurate negative typechecker tests |
| `gocorpus_6344_run` | 422 | 427 | 98.8% | Go/Gno #6344 runtime execution tests |
| `interrealm_6495_ctw` | 14 | 14 | 100.0% | PR #6495 crossing / call-through-wrapper rules |
| `interrealm_6495_lend` | 135 | 135 | 100.0% | PR #6495 lent-closure & callback isolation |
| `interrealm_6495_recover` | 31 | 31 | 100.0% | PR #6495 cross-boundary panic/recover |
| `interrealm_6580_v3` | 46 | 46 | 100.0% | PR #6580 v3 mut/scoped/ro rules (strict `--check-only` `// TypeCheckError:` verified) |
| `zrealm_general` | 510 | 609 | 83.7% | All 609 upstream general `zrealm_*` realm state/storage/banker/cross tests |
| **TOTAL** | **4023** | **4480** | **89.8%** | **Two-sided SHA-256 verified, 0 Perceus leaks** |

## 2. Transparent Proof & Trust Audit (`trust_summary`)

Per [`aion`](https://github.com/ltzmaxwell/aion) `DESIGN.md` Law 5 (in sibling repo `../aion`), every certificate explicitly separates:
- **`proven_fns`**: functions with machine-checked `requires`/`ensures`/`invariant` obligations discharged by `aion-lia-smt-v2` (native `bool`, fixed-width `i8..u64` bounds, QF_LIA + bitmask bounds, Z3 SMT).
- **`runtime_checked_fns`**: normal functions without static contracts, still memory-safe via Perceus RC + bounds/null checks at runtime.
- **`unsafe_fns`**: functions using `extern "C"` / raw FFI.

### 2a. Full `aion.land` Certified Package Summary (Live `bin/.certs/*.cert.json`)

All 44 `aion.land` packages certify with `status=proven unknown=0` purely via `../aion/bin/aionc` + Z3 (no Docker/Silicon container required; optional `GNOPROVE=1`):

| Package Group | Certified Packages | Cert Status | Proven Obligations | Solver Breakdown | `proven_fns` | `runtime_checked_fns` | `unsafe_fns` |
| :--- | ---: | :--- | ---: | :--- | ---: | ---: | ---: |
| `packages/gnovm` | 1 | `proven` | 762/762 | 755 builtin + 7 Z3 | 195 | 582 | 0 |
| `packages/tm2` (`tm2` + 28 subpackages) | 29 | `proven` | 752/752 | 752 builtin | 255 | 912 | 0 |
| `packages/aionland` (`aionland` + 13 subpackages) | 14 | `proven` | 203/203 | 203 builtin | 59 | 328 | 0 |
| **TOTAL (`aion.land`)** | **44** | **`proven`** | **1,717/1,717** | **1,710 builtin + 7 Z3 (`unknown=0`)** | **509** | **1,822** | **0** |
| `../aion/packages/llm` *(AI precompile dep)* | 1 | `proven` | 189/189 | 189 builtin | 102 | 152 | 0 |

*(Top-level facade breakdown: `packages/tm2` facade = `49/49` [12 `proven_fns`, 57 `runtime_checked_fns`, 0 `unsafe_fns`]; `packages/aionland` facade = `47/47` [9 `proven_fns`, 12 `runtime_checked_fns`, 0 `unsafe_fns`].)*

## 3. Anti-Fraud Mutation Testing (Gate 148, `../aion/eval/ref_m47.py`)

In the sibling [`aion`](https://github.com/ltzmaxwell/aion) repository (`../aion/eval/ref_m47.py`), 5 real security bugs are injected directly into live production guards and compiled with `aionc check`; all 5 must be rejected with sound counterexamples:

1. **`packages/gnovm/lend.ao` (`lend_loan_is_live`):** drop `!view_only` guard -> rejected (`E302_POSTCONDITION_UNPROVEN`)
2. **`packages/gnovm/callstart.ao` (`ro_write_permitted`):** allow write when `ro_mode == true` -> rejected (`E302_POSTCONDITION_UNPROVEN`)
3. **`packages/tm2/bft_consensus.ao` (`bft_has_quorum_bool`):** weaken `3 * signed > 2 * total` to `2 * signed > total` -> rejected with sound witness `{"signed_pwr": 2, "total": 3}`
4. **`packages/aionland/sdk.ao` (`bank_transfer_calc`):** corrupt balance conservation -> rejected (`E301_CONTRACT_VIOLATION`)
5. **`packages/aionland/sdk.ao` (`bank_can_debit`):** allow debit exceeding balance -> rejected with sound counterexample

## 4. Honest Current Limitations (`v0.8.0-dev`)

- **Consensus gas (`// Gas:`) is `0 / 48`:** `packages/gnovm/machine.ao` is currently an AST evaluator with rough step metering, not upstream GnoVM's exact OpCode + allocator + store gas schedule (`op_exec.go`).
- **Amino realm state diffs (`// Realm:`) are `0 / 66`:** `packages/gnovm` does not yet emit exact Amino JSON `ObjectID` / `ObjectHash` / `finalizerealm` object diffs.
- **Panic stack traces (`// Stacktrace:`) are `18 / 30`:** `machine.ao` tracks call frames (`pkg/file:line`), while nested multi-panic elision and full AST call-argument printing are tracked for M60.
- **Static `// TypeCheckError:` coverage is `558 / 688`**, and `gnovm_types` (`465/483`), `gnovm_assign_unnamed` (`92/94`), and `zrealm_general` (`503/609`) are actively tracked for M59+.
- **Verification scope is QF_LIA + bit-width/bitmask bounds, not full dependent types or heap separation logic.** Most functions in `packages/gnovm` (`runtime_checked_fns`) are checked at runtime rather than statically proven; `trust_summary` reports this ratio openly.
- **No `v1.0.0` yet:** Language/stdlib APIs remain pre-1.0 (`v0.8.0-dev`) to leave room for future ergonomics improvements.
