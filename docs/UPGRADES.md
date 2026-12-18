# Upgrades at a set height

Rules that may change between releases (gas table, VM behaviour) are chosen by
`rules_version`, which is chain state. A binary carries every rules version it
supports, from `RULES_MIN_SUPPORTED` to `RULES_MAX_SUPPORTED`
(`packages/aionland/pkg/gnoland/upgrade.ao`).

## State

All keys live in the params store, so they are in the app hash and in every
snapshot. Operator settings (halt heights, paths) never are.

| key                     | set by                             |
|-------------------------|------------------------------------|
| `upgrade/authority`     | genesis params (bech32 address)    |
| `upgrade/at_height`     | schedule message from the authority |
| `upgrade/at_version`    | schedule message from the authority |
| `upgrade/rules_version` | EndBlock of `at_height` (absent = 1) |

## Rules

- Only the `upgrade/authority` address may schedule; any other signer is
  refused and the reason names the signer. The height must be above the
  current one, the version must be the current one plus one, and only one
  upgrade may be pending.
- Block `U = at_height` runs the old rules. Its EndBlock sets
  `rules_version = v` once and clears `upgrade_at`; block `U+1` runs the new
  rules. Every node does this at the same height.
- A binary refuses a block, a snapshot or a start from genesis whose
  `rules_version` is outside its supported range; the message names both the
  chain's version and the bound.
- Version 2 adds a base gas charge per VM message (`GAS_VM_MSG_BASE_V2`).

## Code is data

Deployed realms are stored as compiled code inside the VM state and the
snapshot. Any later change to the AST, `BcInstr` or `GnoType` layout is
therefore a snapshot format bump with a migration that upgrades older saved
code on load, and any compiler change that alters bytecode is gated by
`rules_version`, so a node replaying from genesis compiles old deploys with
the old rules.

## Operator steps

Not yet wired end to end (halt-height flag, client command for the schedule
message, snapshot format migration); see the follow-up tasks.
