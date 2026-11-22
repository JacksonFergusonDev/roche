# Manual checks

Checks that automated tests can't cover. Record the date, macOS version and result next to each one when you run it. Don't claim a check you haven't run.

## Memory

- Readings match Activity Monitor: `rochectl memory` app footprints and pressure level agree with Activity Monitor's Memory tab within a few percent.
- Thrashing episode: open enough heavy apps or browser tabs to drive memory pressure to yellow or red and keep working until the system is visibly slow. Run `rochectl record --duration 15m` throughout. Confirm the notification arrives within about a minute of slowness, names the right apps, and **Quit** quits the named app gracefully. Save the recording as a fixture. Only the user should run this one, since it makes the Mac unpleasant to use.
- Hysteresis: after quitting the offender, no second notification arrives while pressure settles.

## Disk

- Readings match Finder and `df -h /System/Volumes/Data`.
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
