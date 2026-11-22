# Keeping disk attribution cheap

Roche must average under 0.5% of a core. Sizing is the expensive part of attribution.

## Measurements (2026-11-21, macOS 27.2.1, `rochectl size --compare-du`, warm caches)

| Folder | Size | Files | Roche | `du -skx` | Difference |
| --- | --- | --- | --- | --- | --- |
| `~/Library/Caches` | 43 GB | 1.19 M | 23.8 s | 23.4 s | +0.02% (15 folders unreadable) |
| `~/Developer` | 42 GB | 514 k | 9.7 s | 9.4 s | 0.00% |
| `~/Downloads` | 61 GB | 9.4 k | 0.29 s | 0.12 s | 0.00% |
| `/opt/homebrew` | 11 GB | 143 k | 2.6 s | 1.2 s | 0.00% |

The sizer agrees with `du` and runs at about the same speed: `du` itself uses `getattrlistbulk` through `fts` on current macOS. The cost is the kernel walking a million entries, so the answer is to walk less often, not faster.

## Decisions

1. **Budget of 0.25 seconds of sizing per one-minute pass**, at utility QoS, so sizing can never use more than 0.42% of a core. SPEC.md's example was 2 seconds (3.3% at full use); the first version used 1 second and measured 1.3% overall (see below). Walks are resumable, so a 24-second folder finishes over about 96 passes, which only matters on a fresh install.
2. **Event-driven buckets are re-sized at most every 5 minutes, stretched by cost**: the interval is the larger of 5 minutes and 1500 times the last sizing time, so a bucket costs at most about 0.07% of a core while it keeps changing. With the first factor, 300, each busy system folder (`/private/var/folders`, `/private/var/db`, `~/Library/Preferences`) could take 0.33% by itself and several were re-sized every 5 minutes.
3. **Events count only toward their own bucket.** Child events (`~/Library/Caches/com.apple.Safari`) don't mark the watchlist parent (`~/Library/Caches`) as changed, because the child bucket is sized on its own and re-walking the 24-second parent hourly would cost about 0.7% of a core by itself. Growth reports drop a parent when a child accounts for most of its growth.
4. **Watchlist folders**: hourly (capped by rule 2) when they have their own events, otherwise daily. Docker's container folder is always hourly, because its disk image grows inside one long-open file.
5. **Quick folders first, then round-robin walks**: folders whose last sizing took under a second are sized at the start of each pass without taking a walk slot. Up to 8 other walks are in progress at once and each pass splits its budget between them, so small folders finish in their first slice while a first-time walk of a huge folder progresses over many passes. Ordering the queue by cost didn't work on a fresh install, where nothing has been sized yet and the first walk picked was the 24-second `~/Library/Caches`.
6. **Low battery** (under 20% and unplugged) skips sizing; events are still counted.

## M6 measurement (2026-11-21)

The first steady-state hour used 1.31% of a core: about 0.46 s a minute in sizing and 0.28 s a minute rebuilding the menu's 3-hour growth report on every memory tick, even with the menu closed. `GrowthReport.removingNested` compared every bucket with every other and rebuilt the list for each match, which is cubic in the roughly 400 buckets a real Mac has. The report is now cached for a minute or until new sizes arrive, and the nesting check binary-searches each folder's contents in byte-sorted paths. With rules 1 and 2 above, awake CPU measured 0.28% and memory 24 to 28 MB; [manual-checks.md](../manual-checks.md) has the details.
