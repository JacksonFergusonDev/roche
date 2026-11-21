# Progress

The maintainer handoff: where things stand, what's open and what's next. Update it when those change or a milestone finishes, not for routine fixes. [CHANGELOG.md](CHANGELOG.md) records user-visible changes and Git history records the rest.

[Spec](SPEC.md) · [Engineering index](engineering/README.md) · [Manual checks](engineering/manual-checks.md)

## State of the project

- M0 done: the skeleton builds, tests, bundles (`just bundle` gives an ad hoc signed `build/Roche.app`) and passes the prek hooks. `rochectl` uses `swift-argument-parser`.
- M1 to M3 done: memory, process and disk samplers (`rochectl sample`, `rochectl memory`, `rochectl record`); SQLite storage with migrations, rollups and retention (`rochectl status`, `prune`, `db-path`); the thrashing state machine, disk forecast and detector, growth report, alert text and notification policy in `MonitorEngine` (`rochectl replay`). Fixtures cover a recorded calm baseline and generated thrashing, flapping and disk cases.
- M4 done except notification delivery: the menu bar app samples on timers in a `Monitor` actor, stores history, shows a popover (Overview, Memory, Disk), posts alerts through `UNUserNotificationCenter` with Quit, Reveal, Show details and Snooze actions, and has a Settings window with thresholds, watchlist, activity monitor and launch at login.
- Tests run through `scripts/swift-test.sh` because Swift Testing needs an explicit plugin path under the Command Line Tools. See [toolchain notes](engineering/toolchain.md).

## Current

- M5: disk attribution (FSEvents buckets, `getattrlistbulk` sizer, watchlist, snapshot count).

## Unresolved

- Notifications are refused for the ad hoc signed bundle on macOS 27.2.1. See [notifications](engineering/notifications.md). Needs the user to check System Settings › Notifications.
- Thrashing defaults come from a calm baseline only; a real thrashing episode is still needed. See [thresholds](engineering/decisions/thresholds.md).
- This Mac has 18 GB free on a 995 GB disk, under SPEC.md's floor (the larger of 10 GB and 5%), so Roche raises a disk alert as soon as it starts.

## Next

- M5 and M6 in [SPEC.md](SPEC.md#milestones).
