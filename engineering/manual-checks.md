# Manual checks

Checks that automated tests can't cover. Record the date, macOS version and result next to each one when you run it. Don't claim a check you haven't run.

## Memory

- Readings match Activity Monitor: `rochectl memory` app footprints and pressure level agree with Activity Monitor's Memory tab within a few percent.
  - 2026-11-22, macOS 27.2.1: passed, checked against the command-line tools behind Activity Monitor's numbers. Floorp's 18 processes came to 4,827 MB in `rochectl sample` and 4,823 MB summed from `footprint` a moment later (0.1%). The pressure level matched `kern.memorystatus_vm_pressure_level` (normal).
- Thrashing episode: run `just record-thrashing`. It records 15 minutes to `Tests/RocheCoreTests/Fixtures/thrashing-real.jsonl`, waits two calm minutes, then runs `just thrash`, which grows until swap traffic during its own sweeps stays above 100 MB/s, holds that for 5 minutes and lets go. It never grows while less than 8 GB of disk is free. Swap use rising is not enough: at first macOS just pushes other apps' idle pages out and the hog runs at memory speed (the first version of the hog stopped there, 2026-11-22). Alternatively record with `just ctl record` while real apps drive memory pressure to red. After the hog lets go, confirm the alert clears once things are calm (the hysteresis check). Confirm the notification arrives within about a minute of slowness, names the right apps, and **Quit** quits the named app gracefully. Save the recording as a fixture. Only the user should run this one, since it makes the Mac unpleasant to use.
  - 2026-11-22, macOS 27.2.1: recorded `thrashing-real.jsonl`. The hog held 9.75 GB at 330 to 370 MB/s of swap for about five minutes. The running app alerted 50 seconds after the hog's own paging began, naming Python with a Quit Python button (not clicked: the hog quits itself). Retuned from it; see [thresholds](decisions/thresholds.md). Disk alerts also fired because swap files grew about 6 GB in a minute.
- Hysteresis: after quitting the offender, no second notification arrives while pressure settles.
  - 2026-11-22, macOS 27.2.1, with the hog: failed. Five minutes after the first alert, one minute after the hog let go, a "Still swapping heavily" reminder named Floorp while swap traffic was about 3 MB/s, because the top app changed while the episode was winding down. Fixed so reminders need heavy swapping right now; the replay of the recording now gives one alert. Not yet re-run live.

## Disk

- Readings match Finder and `df -h /System/Volumes/Data`.
  - 2026-11-22, macOS 27.2.1: passed. Total size matched `df -k /System/Volumes/Data` to the byte; free space differed by 1 MB, read a moment apart.
- Attribution: write a few GB to `~/Downloads/roche-test.bin` with `dd if=/dev/zero of=~/Downloads/roche-test.bin bs=1m count=3000` (not `mkfile -n`, which allocates no blocks, so allocated size doesn't grow), wait for the next sizing of `~/Downloads`, and confirm `rochectl disk --window 1h` lists `~/Downloads` with the growth. Delete the file afterwards.
  - 2026-11-21, macOS 27.2.1: passed. A 3.1 GB test file plus a 3.0 GB zip the user saved at the same time showed as `~/Downloads +6.1 GB`, first in the list. Free space fell 9.0 GB in that hour and folder growth explained 6.1 GB. The test file was deleted. Getting there took four fixes to sizing order (see [attribution cost](decisions/attribution-cost.md)).
- Forecast: on 2026-11-21 (macOS 27.2.1) real activity drove free space from 14 GB to 4.7 GB within an hour, and Roche raised "full in about 13 minutes" and "full in about 5 minutes" alerts (seen in `rochectl alerts`; notification delivery is still blocked). The deliberate test below hasn't been run.
- Forecast: write a large file steadily (for example `dd if=/dev/zero of=~/Downloads/roche-fill.bin bs=1m count=20000`) on a test setup with lowered thresholds, and confirm the time-to-full alert. Delete the file afterwards.
- Full Disk Access: with access off, confirm unreadable buckets are reported and the hint opens the right Settings pane.

## App

- Each notification type fires from the Settings test button, and each action button works.
  - 2026-11-21, macOS 27.2.1: notifications deliver once allowed in System Settings (see [notifications](notifications.md)); the thrashing alerts from `rochectl replay --post` were presented. The user confirmed the notifications appeared and their action buttons worked. Earlier the same day, authorization was refused. `rochectl replay --post` reached the running app: both thrashing alerts from `thrashing-synthetic.jsonl` were received and saved, and `rochectl alerts` listed them.
- Launch at login survives a logout and login.
- Footprint: after an hour of normal use, Roche's average CPU is under 0.5% and its memory under 50 MB (Activity Monitor or `top -pid`).
  - 2026-11-21, macOS 27.2.1, first hour after a restart (`ps` CPU time and `footprint` each minute): 25.3 s of CPU in 3605 s, 0.70% average, while the first-run sizing backlog (857 container caches plus several 10 to 25 second folders) was being worked through. The last minutes ran at about 0.5%. Physical footprint 23 to 26 MB. Memory passes; CPU needs a steady-state hour once the backlog is done.
  - 2026-11-21, macOS 27.2.1, second hour (steady state, same method): 47.3 s of CPU in 3605 s, 1.31% average, flat at 0.7 to 1.0 s a minute, so not a backlog. Physical footprint 57 to 59 MB. Fails both goals. A 60-second `sample` showed about 0.46 s a minute in folder sizing and 0.28 s rebuilding the menu's growth report on every memory tick, nearly all in the cubic `GrowthReport.removingNested`. Fixed by caching the report, making the nesting check near-linear and cutting the sizing budget; see [attribution-cost.md](decisions/attribution-cost.md). Remeasure.
  - 2026-11-21, macOS 27.2.1, third attempt after those fixes: 0.05% CPU and 20 MB, but invalid. No folder had been sized all hour: a walk was stuck in `open()` on a folder that never returned, first in Google Drive's File Provider folder and then in the Photos library. Both are now skipped; see [bucketing.md](decisions/bucketing.md#ignored-folders).
  - 2026-11-21 to 22, macOS 27.2.1, after the skip fixes (same method plus a count of sizing passes): the Mac slept for most of the run, so only the 42 awake minutes count. 7.0 s of CPU in 2524 s, **0.28%**. Physical footprint **24 to 28 MB** throughout. Sizing kept running: 148 passes sized 723 folders over the night. Passes both goals.
  - 2026-11-22, macOS 27.2.1, energy over one minute with `top -stats cpu,idlew,power`: 0.1% CPU, 2 idle wakeups, energy impact 0.1.
