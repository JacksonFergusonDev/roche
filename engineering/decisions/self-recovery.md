# Recovering from stalls

On 2026-11-21 folder sizing stopped twice without any error: a walk blocked in `open()`, first on Google Drive's File Provider folder and then on the Photos library, and held the attribution actor until Roche was restarted. Each cause was fixed on its own (see [bucketing.md](bucketing.md#ignored-folders)), but the next one won't be the same, so Roche also recovers from stalls it can't name.

## Rule

Anything that waits on something outside Roche gets a deadline, and Roche carries on without it when the deadline passes. Three layers, from specific to general:

1. **Known traps are avoided.** Cloud storage, other volumes, `/System` and Photos libraries are never walked, and the sizer turns off placeholder materialization for its thread. These are cheap and keep the layers below for the unforeseen.
2. **Each risky operation has a watchdog.**
   - Sizing runs on a dedicated thread (`Watchdog.run`), not on the actor. `SizingProgress` records which directory the walk is in, by uptime. If it sits in one directory for 30 seconds, the Attributor abandons the thread, quarantines that directory for a week (persisted as `sizing.quarantine`), and the next pass carries on. Real directories take well under a second, even with hundreds of thousands of entries.
   - A thread blocked in the kernel can't be cancelled or killed, only abandoned. After three, sizing stops until Roche restarts, so a systemic problem can't pile up blocked threads.
   - Helper processes (`tmutil`, `brew --cache`) are terminated after 30 seconds, then killed.
   - `rochectl size` uses the same watchdog and reports where it got stuck.
3. **A heartbeat catches everything else.** Sampling beats after every memory and disk tick, and attribution after every pass. `StallWatcher` checks once a minute from its own dispatch queue, away from both actors. If sampling is silent for 5 minutes or attribution for 10, it logs a fault and relaunches Roche, at most once every 6 hours so a stall that recurs after relaunch can't become a loop.

All the clocks are uptime, which stops while the Mac sleeps, so waking up never looks like a stall.

## Trade-offs

- A relaunch exits without the usual shutdown, so up to a minute of unflushed samples is lost. That is better than a monitor that has silently stopped.
- Quarantined folders are left out of their bucket's size until the week is up. Their growth shows up as unexplained disk use rather than not at all.
- A stall inside SQLite or a system framework would be caught only by the heartbeat. Those haven't been seen and would need a specific fix once identified, which the fault log makes possible.
