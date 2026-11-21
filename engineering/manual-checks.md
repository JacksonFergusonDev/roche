# Manual checks

Checks that automated tests can't cover. Record the date, macOS version and result next to each one when you run it. Don't claim a check you haven't run.

## Memory

- Readings match Activity Monitor: `rochectl memory` app footprints and pressure level agree with Activity Monitor's Memory tab within a few percent.
- Thrashing episode: open enough heavy apps or browser tabs to drive memory pressure to yellow or red and keep working until the system is visibly slow. Run `rochectl record --duration 15m` throughout. Confirm the notification arrives within about a minute of slowness, names the right apps, and **Quit** quits the named app gracefully. Save the recording as a fixture. Only the user should run this one, since it makes the Mac unpleasant to use.
- Hysteresis: after quitting the offender, no second notification arrives while pressure settles.

## Disk

- Readings match Finder and `df -h /System/Volumes/Data`.
- Attribution: `mkfile -n 5g ~/Downloads/roche-test.bin` (or copy a large file there), wait two sizing passes, and confirm `rochectl disk --window 1h` lists `~/Downloads` with about 5 GB of growth. Delete the file afterwards.
- Forecast: write a large file steadily (for example `dd if=/dev/zero of=~/Downloads/roche-fill.bin bs=1m count=20000`) on a test setup with lowered thresholds, and confirm the time-to-full alert. Delete the file afterwards.
- Full Disk Access: with access off, confirm unreadable buckets are reported and the hint opens the right Settings pane.

## App

- Each notification type fires from the Settings test button, and each action button works.
  - 2026-11-21, macOS 27.2.1: not yet passing. Notification authorization is refused (see [notifications](notifications.md)). `rochectl replay --post` reached the running app: both thrashing alerts from `thrashing-synthetic.jsonl` were received and saved, and `rochectl alerts` listed them.
- Launch at login survives a logout and login.
- Footprint: after an hour of normal use, Roche's average CPU is under 0.5% and its memory under 50 MB (Activity Monitor or `top -pid`).
