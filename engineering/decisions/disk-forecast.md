# Disk forecast robustness

Question: SPEC.md asks for a Theil-Sen fit over 60 minutes so "one large deletion or copy doesn't dominate". Does plain Theil-Sen achieve that?

Finding: not for a level shift. Theil-Sen resists outlying points, but a deletion is a step: every pair of samples that straddles it gets a biased slope. When the step sits near the middle of the window, about half of all pairs straddle it and the median lands on the biased side. In the `disk-deletion-during-fill` fixture (10 GB an hour fill, 40 GB deletion), plain Theil-Sen reported space as not falling for about seven minutes. A large copy in the same position would show the opposite: a steep fall and a false "full in N minutes" alert.

Decision:

- The **60-minute fit removes steps first**. Any single interval whose change is more than 1 GB and more than six robust deviations away from the median per-interval rate is replaced by the median rate, then Theil-Sen runs on the corrected series.
- The **10-minute fit keeps steps** so it still reacts within two or three minutes to a large download. A sustained download is many consecutive fast intervals, which the short window sees directly.
- Time to full uses the faster of the two falling rates, as SPEC.md says.
- The short fit needs only three samples spanning two minutes; the long fit needs fifteen minutes of samples.

## Swap files

Question: macOS keeps swap files on the data volume, so heavy swapping uses disk. Should the forecast count that?

Finding: in the recorded thrashing episode (`thrashing-real`, 2026-11-22, macOS 27.2.1), free space fell from 35.4 GB to 27.8 GB in two minutes as swap in use rose from 2.2 GB to 9.5 GB, and the short fit raised "full in about 19 minutes" at 3:05. Free space plus swap in use stayed between 36.8 and 38.2 GB for the whole 15 minutes, and free space came back as swap shrank.

Decision: both fits run on free space plus the swap in use at each sample (the latest memory sample's `swapUsedBytes`; at launch, the stored memory samples). Free space shown, time to full and the floor still use real free space, so a disk that is actually short still alerts. Swap that fills the disk anyway is left to the floor alert: by then macOS is already warning about application memory.

Repeat notifications for the same reason (time to full halving, free space halving below the floor) wait at least 5 minutes; escalating to a stronger reason (forecast to floor to urgent) notifies at once. Without the gap, the download fixture sent four notifications in four minutes.

Revisit if real recordings show the step filter hiding genuine bursts, for example a build that writes 2 GB a minute for a few minutes, which the short window should still catch.

## Critical free space

The ordinary disk episode clears after 30 minutes above its floor with no falling trend. On the development Mac that floor is about 50 GB. In December 2026, an urgent warning at 117 MB free was followed by recoveries well below that floor and several drops to about 1 GB. The previous alert's forecast and free-space values kept the repeat rules from warning again. See the [incident and replay plan](../disk-alert-reliability-plan.md).

Use raw free space for a separate critical warning, at or below the smaller of 5 GB and 20% of the ordinary floor. It rearms after five monitored minutes at or above 125% of that threshold. A sustained shortage gets a reminder every four hours. Those defaults keep the critical warning useful during a partial recovery and limit restarts, brief fluctuations and prolonged shortages to a predictable number of alerts. The critical warning takes precedence when the forecast also qualifies on the same sample. Snooze and the notification ceiling still apply.

Roche records notification submission separately in the unified log. If macOS rejects a critical notification or Roche's ceiling defers it, the next attempt waits at least the ordinary five-minute repeat gap and requires a fresh critical reading. Retries share the original alert history entry. macOS decides whether to present a banner after accepting the request.
