# Progress

The maintainer handoff: where things stand, what's open and what's next. Update it when those change or a milestone finishes, not for routine fixes. [CHANGELOG.md](CHANGELOG.md) records user-visible changes and Git history records the rest.

[Spec](SPEC.md) · [Engineering index](engineering/README.md) · [Manual checks](engineering/manual-checks.md)

## State of the project

- M0 done: the skeleton builds, tests, bundles (`just bundle` gives `build/Roche.app`, signed with the local identity from `just signing` or ad hoc without it) and passes the prek hooks. `rochectl` uses `swift-argument-parser`.
- M1 to M3 done: memory, process and disk samplers (`rochectl sample`, `rochectl memory`, `rochectl record`); SQLite storage with migrations, rollups and retention (`rochectl status`, `prune`, `db-path`); the thrashing state machine, disk forecast and detector, growth report, alert text and notification policy in `MonitorEngine` (`rochectl replay`). Fixtures cover a recorded calm baseline and generated thrashing, flapping and disk cases.
- M4 done except notification delivery: the menu bar app samples on timers in a `Monitor` actor, stores history, shows a popover (Overview, Memory, Disk), posts alerts through `UNUserNotificationCenter` with Quit, Reveal, Show details and Snooze actions, and has a Settings window with thresholds, watchlist, activity monitor and launch at login.
- M6 done, including the retune against a recorded thrashing episode.
- M5 done: FSEvents on the data volume folded into buckets with a resumable event ID, a resumable `getattrlistbulk` sizer (matches `du -skx`) run within a 0.25-second-per-minute budget, the watchlist, the local snapshot count, and growth reports in alerts, the menu and `rochectl disk`. `rochectl size` benchmarks against `du`.
- Tests run through `scripts/swift-test.sh` because Swift Testing needs an explicit plugin path under the Command Line Tools. See [toolchain notes](engineering/toolchain.md).

## Current

- Disk details and `rochectl disk` show recent sizes for known caches and container storage, with commands you can copy. See [cache attribution](engineering/decisions/cache-attribution.md) for coverage and cleanup scope.
- M6 merged (PR 4): README, footprint under the goal (0.28% CPU awake, 24 to 28 MB), and stall recovery in three layers ([self-recovery](engineering/decisions/self-recovery.md)).
- Permissions and guardrails merged (PR 5): a setup window asks for notifications, Full Disk Access and open at login once; a stable signing identity keeps grants across rebuilds (verified on this Mac, see [permissions](engineering/decisions/permissions.md)); no guarded folder is read without Full Disk Access; [guardrails](engineering/decisions/guardrails.md) cap notifications, CPU, memory and history writes. Every milestone in SPEC.md is done.
- Thrashing retuned against a recorded episode (`just record-thrashing`): the 40 MB/s entry threshold stays, the exit level rose to half of it, and reminders need heavy swapping right now. See [thresholds](engineering/decisions/thresholds.md). The disk forecast leaves out swap files, so thrashing no longer raises "disk will be full" alerts ([disk forecast](engineering/decisions/disk-forecast.md)).

## Unresolved

- The CPU guard caused the hour-long gaps in folder measuring up to 2026-12-25 and now pauses sizing only when sizing is the cost ([guardrails](engineering/decisions/guardrails.md)). Roche can still be over 2% during file event storms; after installing this build, check `/usr/bin/log show` for "not pausing sizing". The menu's [health note](engineering/decisions/health.md) hasn't been checked by eye.
- The thrashing recording uses the memory hog, the worst case. Real-app thrashing may be milder; record one if alerts seem late or missing.
- Without Full Disk Access, guarded folders are skipped and the Trash and some container caches are reported as unreadable. This Mac now has Full Disk Access.
- A disk alert could stay quiet through repeated drops to critical free space. The [December incident replay](engineering/disk-alert-reliability-plan.md) now verifies the independent critical warning in the implementation branch. Verify notification delivery with Focus on the installed build before closing the incident.

## Next

- Decide how ordinary low disk warnings should rearm: 6 of 11 low disk periods get none. The candidates are in [backtest](engineering/decisions/backtest.md#open-ordinary-low-disk-warnings-go-missing).
- User-only manual checks in [manual-checks.md](engineering/manual-checks.md): launch at login across a logout, and the Full Disk Access hint.
