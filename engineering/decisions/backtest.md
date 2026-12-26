# Judging alert rules on recorded history

`rochectl backtest` replays the database through the same `MonitorEngine` the app runs, with the notification ceiling, and scores the alerts it would raise beside the ones Roche raised at the time. It opens the database read only. Give a threshold (`--swap-threshold`, `--renotify-minutes`, `--disk-floor` and so on) to add a column with that change.

## What can be replayed

Retention sets the limit: memory samples are kept 48 hours, disk and app samples 14 days, folder sizes 90 days and alerts for a year. Disk rules can be replayed over two weeks, memory rules over two days only. Stored alerts came from whichever version was running, so they describe the past and don't test a change.

Where the replay differs from the live app:

- App samples are stored once a minute. The live engine sees them every 10 seconds while pressure is up.
- The replay never restarts, so it forgets nothing an app restart would, and it always uses the default settings, not yours.
- It starts at the oldest sample, which may be in the middle of a shortage.
- Snoozes aren't recorded, so they aren't replayed.
- Before the memory samples start, the disk forecast can't add swap files back.
- Roche saves no samples with under 1 GB free (see [guardrails.md](guardrails.md)), so the worst of a shortage is a gap, like sleep. A period's lowest point is lowered by stored disk alerts in or just after it, which are still saved. A fall that goes straight under 1 GB without a saved sample below the floor isn't seen as a period.
- Whether a stored alert was delivered isn't recorded, so the number held by the ceiling is only known for the replay.

## Definitions

- **Episode:** alerts of one kind, each within 30 minutes of the one before. A **repeat** is any alert after the first.
- **Nothing new:** a memory repeat with the same top app and no higher pressure, or a disk repeat with no stronger reason and free space less than a tenth lower.
- **Per watched day:** alerts of one kind during that kind's replayable period, over the time its samples cover. Stored and replayed can be compared on this.
- **Per calendar day:** every stored alert of one kind over all the time scored, from `--since` or the start of history. It can't be compared with the replay.
- **Low disk period:** free space under the alert floor, until it has been above it for 30 watched minutes. It is **missed** if no alert was sent from an hour before it to its end.
- **Warning time:** from a period's first alert to critical free space, or else its lowest sample.
- **Thrashing delay:** from swapping reaching the threshold and staying there (15-second average) to the episode's first alert.
- **Drop explained:** the share of a disk alert's drop that its named folders grew by. Alerts with no folder measurements to compare are counted separately.

Samples more than 30 seconds (memory) or 5 minutes (disk) apart mean the Mac slept, Roche wasn't running or the disk had under 1 GB free. That time doesn't count as watched, doesn't end a low disk period and is never crossed to measure warning time or delay. Periods, onsets and critical levels are always judged with the default thresholds, so two configurations are scored against the same facts.

## Baseline

Measured with the rules before the floor warning rearmed (see below).

One 16 GB Mac, 2026-12-26. Stored alerts cover 2026-11-21 onwards; the replay covers 12.7 watched days of disk and 2.0 days of memory.

| | Stored | Replayed |
| --- | --- | --- |
| Alerts (memory, disk) | 117 (50, 67) | 29 (2, 27) |
| Memory alerts in the replayed period (per watched day) | 2 (1.0) | 2 (1.0) |
| Disk alerts in the replayed period (per watched day) | 13 (1.0) | 27 (2.1) |
| Per calendar day, all history (memory, disk) | 1.4, 1.9 | |
| Memory episodes, repeats, nothing new | 36, 14, 10 | 2, 0, 0 |
| Disk episodes, repeats, nothing new | 35, 32, 13 | 24, 3, 0 |
| Critical warnings | 3 | 20 |
| Held by the hourly ceiling | not recorded | 0 |
| Low disk periods, missed | 11, 8 | 11, 6 |
| Warning time, median (periods measured) | 0 s (3) | 60 s (4) |
| Thrashing delay, median (alerts measured) | 15 s (2) | 15 s (2) |
| Drop explained, median (alerts) | 2% (33) | 7% (6) |
| Alerts after a drop with folders unmeasured | 31 | 20 |

The replay raises about twice the disk alerts of the app over the same days, mostly critical warnings, which the app has only had recently. Nothing here is an improvement over what you saw.

## How much of a drop the folders explain

| Disk alerts after a drop | Stored: unmeasured, median explained | Replayed: unmeasured, median explained |
| --- | --- | --- |
| Before 2026-12-21 | 30 of 57, 2% of 27 | 17 of 17, none |
| 2026-12-21 to 24 | 1 of 3, 0% of 2 | 3 of 5, 22% of 2 |
| 2026-12-25 | 0 of 4, 7% of 4 | 0 of 4, 7% of 4 |

Folder measuring barely ran between late November and 2026-12-21, so most alerts then had nothing to name. It isn't the whole story: on 2026-12-25 the reports compared 877 to 889 folders and still explained a median of 7%. The likely causes, not proven here, are the two found just before this: new build folders that were never sized, and an hour-long pause whenever Roche's CPU use was high (see [attribution-cost.md](attribution-cost.md) and [guardrails.md](guardrails.md)). Run the backtest again after the build with both fixes has run for a while.

## Memory repeat rules: a lull rule was considered and not justified

Memory repeats come mostly from new episodes, not from reminders: swapping stops for three minutes, the episode ends, and the next burst with the same app on top notifies again, as soon as 8 minutes later. The rule considered held a new episode within 15 minutes of the last memory notification, with the same top app and no newly critical pressure. It was dropped:

- A second episode that was over before the 15 minutes passed was never announced, where it is today.
- When the hourly ceiling had held the first alert, the next episode was held too, so neither was delivered.
- Critical pressure that came back was held.
- Only 3 of 50 stored alerts would have qualified, and the replay of real history was identical with and without it.
- The measures here can't show the cost. An episode is alerts within 30 minutes, so a held restart looks like a removed repeat, never a missed episode.

The memory rules are unchanged. The `thrashing-restarts` fixture tests that episodes that stop and start again each notify.

## Ordinary low disk warnings: rearmed after a recovery

Under the first rules, six of the 11 low disk periods got no alert in the replay. None reached the critical level (their lowest points were 15 to 50 GB), so critical warnings are not involved. The episode stayed open from 2026-12-12 to 25 because free space counted as falling in 6,918 of 7,364 samples above the floor: clearing needs 30 minutes with no falling trend at all, and any negative slope counts. While it was open, a floor warning needed free space to halve.

Each candidate was prototyped over the same 12.7 days. All keep the same 20 critical warnings. How often to hear from Roche is a product choice, and the owner chose the last row on 2026-12-26.

| Rule | Disk alerts | Periods missed, of 11 | Repeats with nothing new |
| --- | --- | --- | --- |
| First rules | 27 | 6 | 0 |
| Ignore slopes under 10 MB an hour | 43 | 2 | 2 |
| Ignore slopes under 100 MB an hour | 62 | 1 | 3 |
| Clear when time to full is over 24 hours | 72 | 0 | 4 |
| Rearm the floor warning after 30 minutes above the floor | 53 | 0 | 3 |
| The same, and "time to full halved" counts only under 1 hour | 50 | 0 | 0 |
| Rearm after 30 minutes above 125% of the floor, with the same 1 hour limit | 43 | 1 | 0 |

The last two remove nearly all the misses without repeats that say nothing. The last one does it with the fewest alerts.

**The rule.** Free space at or above 125% of the floor for 30 monitored minutes rearms the floor warning, whether or not the trend is falling, so the next fall below the floor warns once more. Sleep and missed samples restart the 30 minutes, as they do for critical warnings (`SustainedRecovery`). The rearm is saved with the last notice, so it survives a restart. "Time to full halved" repeats a warning only once it is under an hour, because days halving to fewer days isn't news. Critical warnings, snooze and the hourly ceiling work as before.

**Result,** on a copy of the history from 2026-12-26 (12.8 watched days, a slightly later window than the table above):

| | First rules | Rearmed |
| --- | --- | --- |
| Disk alerts (per watched day) | 31 (2.4) | 48 (3.8) |
| Critical warnings | 19 | 19 |
| Low disk periods missed, of 11 | 6 | 1 |
| Repeats with nothing new | 0 | 0 |
| Warning time, median (periods measured) | 0 s (5) | 111 min (8) |

## Revisit when

- A few weeks of history exist from a version that measures folders reliably and sends critical warnings.
- Memory samples are kept longer, or a thrashing day is recorded with `rochectl record`, so memory rules can be tested on more than two days.
