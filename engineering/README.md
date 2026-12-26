# Engineering index

Notes for working on Roche. [SPEC.md](../SPEC.md) is the build contract.

- [Manual checks](manual-checks.md): checks that need a real Mac, permissions or a human.
- [Readings](readings.md): how Roche's numbers compare with df, sysctl and top.
- [Notifications](notifications.md): what was found when notifications didn't appear from the ad hoc signed bundle.
- [Disk alert reliability plan](disk-alert-reliability-plan.md): how to warn again when the disk gets critically low after an earlier alert.
- [Toolchain notes](toolchain.md): running Swift Testing under the Command Line Tools, bundling paths.
- [Decisions](decisions/): one file per decision SPEC.md left open, with the reasoning.
  - [Thrashing thresholds](decisions/thresholds.md)
  - [Disk forecast robustness](decisions/disk-forecast.md)
  - [Judging alert rules on recorded history](decisions/backtest.md)
  - [Naming deviations](decisions/naming.md)
  - [App shell](decisions/app-shell.md)
  - [Where command-line processes came from](decisions/process-origin.md)
  - [Bucket depth rules](decisions/bucketing.md)
  - [Keeping disk attribution cheap](decisions/attribution-cost.md)
  - [Cache and tool storage attribution](decisions/cache-attribution.md)
  - [Keeping the database under 100 MB](decisions/storage-size.md)
  - [Recovering from stalls](decisions/self-recovery.md)
  - [Permissions without prompts](decisions/permissions.md)
  - [Guardrails](decisions/guardrails.md)
  - [Saying when Roche is partly blind](decisions/health.md)
