# Progress

The maintainer handoff: where things stand, what's open and what's next. Update it when those change or a milestone finishes, not for routine fixes. [CHANGELOG.md](CHANGELOG.md) records user-visible changes and Git history records the rest.

[Spec](SPEC.md) · [Engineering index](engineering/README.md) · [Manual checks](engineering/manual-checks.md)

## State of the project

- M0 done: the skeleton builds, tests, bundles (`just bundle` gives an ad hoc signed `build/Roche.app`) and passes the prek hooks. `rochectl` uses `swift-argument-parser`.
- M1 to M3 done: memory, process and disk samplers (`rochectl sample`, `rochectl memory`, `rochectl record`); SQLite storage with migrations, rollups and retention (`rochectl status`, `prune`, `db-path`); the thrashing state machine, disk forecast and detector, growth report, alert text and notification policy in `MonitorEngine` (`rochectl replay`). Fixtures cover a recorded calm baseline and generated thrashing, flapping and disk cases.
- M4 done except notification delivery: the menu bar app samples on timers in a `Monitor` actor, stores history, shows a popover (Overview, Memory, Disk), posts alerts through `UNUserNotificationCenter` with Quit, Reveal, Show details and Snooze actions, and has a Settings window with thresholds, watchlist, activity monitor and launch at login.
- M5 done: FSEvents on the data volume folded into buckets with a resumable event ID, a resumable `getattrlistbulk` sizer (matches `du -skx`) run within a 1-second-per-minute budget, the watchlist, the local snapshot count, and growth reports in alerts, the menu and `rochectl disk`. `rochectl size` benchmarks against `du`.
- Tests run through `scripts/swift-test.sh` because Swift Testing needs an explicit plugin path under the Command Line Tools. See [toolchain notes](engineering/toolchain.md).

## Current

- M6 in progress on `feat/tuning-and-polish`: README written, app samples stored once a minute (not yet installed). First-hour footprint: 0.70% CPU (sizing backlog), 26 MB. Next: install that build, measure a steady-state hour, record a real thrashing episode (user) and retune, then open the PR.

## Unresolved

- Notification action buttons (Quit, Reveal, Show details, Snooze) haven't been clicked through yet. Notifications themselves deliver since the user allowed them in System Settings; see [notifications](engineering/notifications.md).
- Thrashing defaults come from a calm baseline only; a real thrashing episode is still needed. See [thresholds](engineering/decisions/thresholds.md).
- Without Full Disk Access, about 850 container caches and the Trash can't be sized; they're reported as unreadable.
- This Mac has 18 GB free on a 995 GB disk, under SPEC.md's floor (the larger of 10 GB and 5%), so Roche raises a disk alert as soon as it starts.

## Next

- M6 in [SPEC.md](SPEC.md#milestones).
