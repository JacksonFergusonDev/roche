# Saying when Roche is partly blind

On 2026-12-10 and 2026-12-16, disk alerts fired while no folder had been measured for hours or days, although file events were still being counted. Nothing said the "why" was missing. Both happened on the build from before the 2026-12-21 sizing fix, in which a quick folder that outgrew the pass budget was restarted every pass, so nothing else was measured. The few rows recorded around then fit that. Later gaps of an hour or more, on the fixed build, were the CPU guard pausing sizing ([guardrails](guardrails.md)), as its faults in the system log show.

## Rule

One pure evaluation, `Health.evaluate` in RocheCore, turns stored history and state into checks with a severity, a sentence and what to do. `rochectl doctor` prints all of them and exits with status 1 when any is a problem. The menu shows one line from the same evaluation, computed with the rest of the snapshot, and raises no notifications.

| Check | Not ok when |
| --- | --- |
| App | Not running (the only problem reported then, besides the database's own) |
| Memory and disk readings | Older than 5 minutes |
| Folder measurements | Behind (see below). A problem that suggests reopening Roche only with no pause, no stop and no walk in progress; otherwise a notice |
| Pause, stuck folders | Folder measuring paused (battery, Low Power Mode and heat are notices; a CPU pause is a problem once behind), folders set aside, or measuring stopped |
| Full Disk Access, notifications, history | Off, off, or paused under 1 GB free |
| Database (`rochectl` only, except size) | Over 100 MB, failing `PRAGMA quick_check`, or a different schema version |

Nothing is overdue until the Mac has been awake and the app running that long (`kern.waketime` and the process start time).

## Behind

The age of the newest measurement says little. On an idle night one slow folder walks for many passes with nothing else to finish, and during a storm one trivial folder can be measured while the busy ones wait. So a changed folder is waiting from the later of when it changed and when it was due again, counting only awake time, and Roche is behind when folders that have waited over 30 minutes hold at least 1,000 events and at least half of all pending events (`BucketTracker.isBehind`). Disk alerts, the menu and `rochectl disk` use the same flag to say Roche hasn't measured folders recently, instead of that it couldn't find what used the space. A database from a build that doesn't record the flag falls back to 1,000 events in the last half hour or so with nothing measured in 30 minutes.

## State

The app saves what only it knows (pause, when it fell behind and whether a walk is in progress, stuck walks, Full Disk Access, notifications, paused history) as JSON under `health.app` in the `state` table, only when it changes. `rochectl doctor` opens the database read-only, so it never creates or migrates it. A database from a build without this key skips the checks it can't answer. State is decoded field by field, so older and newer builds keep what they understand. Times more than a minute ahead of the clock count as unknown. Fresh samples mean the app is running even if no process matches by name. Notification status is rechecked when you open the menu or Settings, and hourly.
