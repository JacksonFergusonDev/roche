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
4. **Watchlist folders**: hourly (capped by rule 2) when they have their own events, otherwise daily. OrbStack and Docker Desktop are always hourly, because their disk images grow inside long-open files. Known caches without a measurement in the last day take priority over old event backlogs.
5. **New folders and measured folders each get half of a pass** (2026-12-25). Half of each pass is kept for folders Roche has never measured and half for measuring others again, busiest first in both, and either side takes what the other doesn't use. The half for measured folders is split the same way between quick folders (sized in under a quarter of a pass) and resumable walks, and each side has four of the eight walk slots, so slow walks on one can't shut out the other. A quick walk that runs out of time joins the resumable queue for its next attempt. The plan is `SizingPlan` and `SizingPass` in RocheCore. Before this, `BucketTracker.due` ranked every changed folder measured before above every changed folder never measured. Small folders went to the quick queue and left the resumable walks their half, but slow folders measured before (a quarter of a second and up, some of them several seconds) sat in front of new ones in that queue and kept refilling its slots, so six new Cargo `target` folders with 43,000 to 250,000 events each went unmeasured for over three hours while free space fell by tens of gigabytes. A walk of one takes 1 to 3 seconds, so six of them need 1 to 2 hours of passes in their half. The cost: while new folders are waiting, slow folders measured before get a quarter of a pass instead of half. `BusyNewFoldersRegressionTests` replays this; with the old order none of the six is measured in three hours, and with this one all are within 100 minutes.
6. **Low battery** (under 20% and unplugged) skips sizing; events are still counted.
7. **A folder created inside a report's window grew from zero** (2026-12-25), even if it was measured only once. The evidence is the folder's birth time, read with one `fstat` when its walk opens it, and stored (`bucket_sizes.created`) only when Roche had never measured the folder or last found it missing or empty. A first measurement alone is not evidence, and neither is a new birth time over a folder that held something when last measured, since it may have been deleted and recreated with contents before the window; two measurements still give its net change. A measurement that finds the folder missing counts as zero bytes, so a deleted worktree doesn't keep reporting its growth. App bundles never count from zero, because an update replaces the folder. The known gap: files moved into a newly made folder look like growth there.

Not addressed: on the Mac this was measured on, about 25 walks a day of empty folders under `~/Library/Containers` took 5 seconds each, apparently in a single blocking call, which overshoots the pass deadline by that much.

## M6 measurement (2026-11-21)

The first steady-state hour used 1.31% of a core: about 0.46 s a minute in sizing and 0.28 s a minute rebuilding the menu's 3-hour growth report on every memory tick, even with the menu closed. `GrowthReport.removingNested` compared every bucket with every other and rebuilt the list for each match, which is cubic in the roughly 400 buckets a real Mac has. The report is now cached for a minute or until new sizes arrive, and the nesting check binary-searches each folder's contents in byte-sorted paths. With rules 1 and 2 above, awake CPU measured 0.28% and memory 24 to 28 MB; [manual-checks.md](../manual-checks.md) has the details.
