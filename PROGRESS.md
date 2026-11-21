# Progress

The maintainer handoff: where things stand, what's open and what's next. Update it when those change or a milestone finishes, not for routine fixes. [CHANGELOG.md](CHANGELOG.md) records user-visible changes and Git history records the rest.

[Spec](SPEC.md) · [Engineering index](engineering/README.md) · [Manual checks](engineering/manual-checks.md)

## State of the project

- M0 done: the skeleton builds, tests, bundles (`just bundle` gives an ad hoc signed `build/Roche.app`) and passes the prek hooks. `rochectl` uses `swift-argument-parser`. No monitoring is implemented yet.
- Tests run through `scripts/swift-test.sh` because Swift Testing needs an explicit plugin path under the Command Line Tools. See [toolchain notes](engineering/toolchain.md).

## Current

- M1: live samplers, `rochectl sample`, `rochectl memory` and `rochectl record`.

## Unresolved

- Thrashing thresholds in SPEC.md are guesses until a baseline and a real episode are recorded (M1 and M6).

## Next

- M2 through M6 in [SPEC.md](SPEC.md#milestones).
