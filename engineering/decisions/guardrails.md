# Guardrails

Roche must never be the cause of the problem it reports, and a bug must not turn it into a nuisance. Alongside the stall recovery in [self-recovery.md](self-recovery.md), these limits hold whatever the settings say or whatever slips past the detectors. The rules live in RocheCore (`Guardrails.swift`, `Heartbeat.swift`, `FolderAccess.swift`) and are unit-tested.

| Guardrail | Limit | Why |
| --- | --- | --- |
| Settings | Every value is clamped to a safe range when loaded and whenever it changes; non-numbers fall back to defaults. Watchlist entries must be absolute or under `~/`, can't be the whole disk or home folder, and are capped at 100. | A swap threshold of 0 would alert constantly; a watchlist entry of `/` would size the disk every hour. |
| Notifications | At most 6 an hour, under the detectors' own rules. Tests you ask for don't count. | A flapping signal or a policy bug can't flood you. |
| CPU | Over 10 minutes of awake time, more than 2% of a core (four times the goal) pauses folder sizing for an hour. | Sizing is the only optional, open-ended work. |
| Memory | A footprint over 250 MB (five times the goal) relaunches Roche, at most once every 6 hours. | Most likely a leak; a fresh start fixes it. |
| Battery and heat | Sizing pauses below 20% battery, in Low Power Mode, and when the Mac's thermal state is serious or critical. | Optional work gives way. |
| Disk | Under 1 GB free, Roche stops adding to its history; alerts and detector state are still saved. | Roche shouldn't take the last of your disk. |
| Permissions | Without Full Disk Access, guarded folders are never read ([permissions.md](permissions.md)). | No prompts. |
| Destructive actions | Unchanged: Roche quits an app only when you click Quit, gracefully, and never deletes files or changes settings. | SPEC.md. |

Roche's own CPU and footprint are sampled once a minute on the stall watcher's queue (`getrusage`, `proc_pid_rusage`), which costs microseconds.

Not done: crash-loop detection (starting in a reduced mode after several quick crashes). Roche hasn't crashed in use; add it if it does.
