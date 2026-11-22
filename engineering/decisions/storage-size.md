# Keeping the database under 100 MB

SPEC.md targets a database under 100 MB. Estimated steady-state size with SPEC.md's retention:

| Table | Rate | Retention | Rows | Approx. size |
| --- | --- | --- | --- | --- |
| `memory_samples` | every 5 s | 48 h | 34 560 | 3 MB |
| `app_memory_samples` | 20 groups a minute | 14 days | 403 200 | 12 MB |
| `disk_samples` | every 60 s | 14 days | 20 160 | 1 MB |
| `bucket_sizes` | a few hundred buckets, mostly daily, active ones every 5 to 60 min | 90 days | up to about 500 000 | 15 MB |
| `hourly_rollups` | 5 metrics an hour | 1 year | 43 800 | 2 MB |

Decision: **app samples are stored at most once a minute**, even while they are taken every 10 seconds under memory pressure. The detector and the menu use every sample from memory; history only feeds 15- and 60-minute growth, which minute resolution serves. Storing every 10-second sample would be about 2.4 million rows (60 to 75 MB) on a Mac that sits at warning pressure for days, as the development Mac does.

Tables use `WITHOUT ROWID` with time-leading keys, and app and bucket names are stored once in `app_groups` and `buckets`.

Revisit if `rochectl status` shows the file growing past about 50 MB.
