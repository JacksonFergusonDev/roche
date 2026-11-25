# Thrashing thresholds

Status: tuned against a calm baseline and a recorded thrashing episode on one 16 GB Mac (2026-11-22). Real-app thrashing, which may be milder than the memory hog's, is still unrecorded.

## Data so far

- `Tests/RocheCoreTests/Fixtures/calm-baseline.jsonl`: 10 minutes recorded on 2026-11-21 (macOS 27.2.1, 16 GB Apple silicon) while `swift build` and the test suite ran repeatedly. The Mac stayed responsive.
  - Memory pressure was `warning` in every sample. Floorp alone had a 22 GB footprint on a 16 GB machine, and swap used sat at 8.6 GB of 10 GB.
  - Swap traffic (swap-ins plus swap-outs) averaged 4.8 MB/s, peaked at 123 MB/s for a single 5-second sample, and peaked at 27 MB/s averaged over 45 seconds.

- `Tests/RocheCoreTests/Fixtures/thrashing-real.jsonl`: 15 minutes recorded on 2026-11-22 (macOS 27.2.1, same Mac) with `just record-thrashing`. Calm until 2:00; then `just thrash` grew to 9.75 GB, held it and let go at 7:56; calm after.
  - 2:00 to 2:40: macOS paged out other apps' idle memory. Swap traffic averaged up to 120 MB/s over 45 seconds, but pressure went back to normal, so this is correctly not thrashing.
  - 2:40 to 7:56: the hog's own pages swapped out and in. Pressure stayed at warning (never critical) and the 45-second average held at 320 to 370 MB/s, about 9 times the threshold.
  - After it let go, the average fell under 10 MB/s within 50 seconds. Single 60 to 100 MB/s bursts lifted it to 13 MB/s twice in the next five minutes.
  - Replayed, Roche alerts at 3:22, about 40 seconds after the hog's own paging began, naming Python. The episode ends at 11:44.

## Decisions

1. **Swap threshold 40 MB/s, not SPEC.md's 20 MB/s.** With 20 MB/s the calm baseline raises a thrashing alert three minutes in, from a burst while compiling. 40 MB/s gives about 1.5 times headroom over the calm 45-second peak (27 MB/s). The recorded episode ran at 9 times the threshold, and when the alert fires is set by the pressure requirement (decision 3), not the threshold, so raising it would buy little. It stays at 40 so milder real-app thrashing is still caught.
2. **The episode ends once pressure is below critical, not only at normal.** SPEC.md says to exit after pressure has been normal for 3 minutes. This Mac sits at warning pressure for hours with no swap traffic, so requiring normal would keep an episode open indefinitely and send a reminder every 15 minutes. The exit requires swap traffic under half the threshold (20 MB/s) for 3 minutes. It was a quarter (10 MB/s) until the recorded episode showed post-episode bursts lifting the average to 13 MB/s, enough to restart the 3 minutes.
3. **Entering still requires warning pressure throughout the 45-second window**, plus the window average above the threshold. Swap bursts at normal pressure only mark the state `elevated`.
4. **`elevated` holds for 60 seconds before dropping to `calm`**, so the menu bar icon doesn't flicker with short bursts. This doesn't affect alerts.
5. **Re-notify within an episode** after 15 minutes (SPEC.md), or when the top app changes, but not sooner than 5 minutes after the last notification so two apps of similar size don't trade places every sample. Only while still swapping heavily (the window average at or above the threshold, or critical pressure): in the recorded episode the top app changed a minute after the hog quit, while the episode was winding down, and earned a "still swapping heavily" reminder that wasn't true.

## Revisit when

- A recording of real apps thrashing exists: check that it clears 40 MB/s at warning pressure, since the hog's pattern (every page touched in a loop) is the worst case.
- Users on 8 GB Macs report missed or spurious alerts; the threshold may need to scale with physical memory.

## Menu status

The menu and menu bar icon follow `ThrashingDetector.status`, not `state`. `state` keeps an episode open through three quiet minutes and holds `elevated` for a minute so notifications don't flap; that made the menu say "Swapping heavily" for minutes after you quit the app causing it (reported 2026-11-24). `status` uses the last 15 seconds of samples: `recovering` while an episode is open but swapping has eased, and `calm` as soon as pressure is normal and swap traffic is under the exit level. Notifications still follow `state`. The app list also refreshes when any app quits or the menu opens, at most every 3 seconds, so a quit app's memory leaves the list at once.

The headline wording comes from `MemoryStatus.headline(pressure:)` with the same pressure reading the Pressure row shows, and the headline's swap figure is `recentSwapRate`, the value `status` uses. `elevated` at normal pressure (swap traffic over the exit level) reads "Swap traffic is up"; before this it read "Memory pressure is up" above "Pressure: Normal" (reported 2026-11-25). The disk dot and the icon follow `MonitorEngine.currentDiskReasons` rather than the detector's held alert state.
