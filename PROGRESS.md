# Progress

The maintainer handoff: where things stand, what's open and what's next. Update it when those change or a milestone finishes, not for routine fixes. [CHANGELOG.md](CHANGELOG.md) records user-visible changes and Git history records the rest.

[Spec](SPEC.md) · [Engineering index](engineering/README.md) · [Manual checks](engineering/manual-checks.md)

## State of the project

- M0 done: the skeleton builds, tests, bundles (`just bundle` gives an ad hoc signed `build/Roche.app`) and passes the prek hooks. `rochectl` uses `swift-argument-parser`.
- M1 to M3 done: memory, process and disk samplers (`rochectl sample`, `rochectl memory`, `rochectl record`); SQLite storage with migrations, rollups and retention (`rochectl status`, `prune`, `db-path`); the thrashing state machine, disk forecast and detector, growth report, alert text and notification policy in `MonitorEngine` (`rochectl replay`). Fixtures cover a recorded calm baseline and generated thrashing, flapping and disk cases.
- Tests run through `scripts/swift-test.sh` because Swift Testing needs an explicit plugin path under the Command Line Tools. See [toolchain notes](engineering/toolchain.md).

## Current

- M4: the menu bar app.

## Unresolved

- Thrashing defaults come from a calm baseline only; a real thrashing episode is still needed. See [thresholds](engineering/decisions/thresholds.md).
- This Mac has 18 GB free on a 995 GB disk, under SPEC.md's floor (the larger of 10 GB and 5%), so Roche raises a disk alert as soon as it starts.

## Next

- M4 through M6 in [SPEC.md](SPEC.md#milestones).
