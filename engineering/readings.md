# How Roche's readings compare with the system's tools

Checked on 2026-11-21, macOS 27.2.1 (26B131), Apple silicon, 16 GB memory, 995 GB data volume. Command-line comparisons only; the Activity Monitor and Finder comparisons in [manual checks](manual-checks.md) are still open.

## Memory

- Pressure: `rochectl sample` reported `warning`, matching `sysctl kern.memorystatus_vm_pressure_level` (2).
- Swap used: 8.6 GB of 10 GB, matching `sysctl vm.swapusage` (8825 MB of 10240 MB). Roche shows memory sizes in binary units like Activity Monitor, so 8825 MiB prints as 8.6 GB.
- Page size comes from `host_page_size` (16 KB here) rather than the `vm_kernel_page_size` global, which Swift 6 strict concurrency treats as unsafe shared state.

## Per-app footprint

- `top -o mem` lists single processes (for example `Floorp GPU Helper` 2474M, `floorp` 2168M), while `rochectl memory` sums a whole app (Floorp 22 GB across 57 processes). The per-process numbers agree with `top`'s MEM column, which is also the physical footprint.
- About 170 processes belong to root or other users and return `EPERM` from `proc_pid_rusage`; they are skipped and counted, as SPEC.md says.
- XPC services that live inside system frameworks (for example `com.apple.WebKit.WebContent`, the open and save panel service) can't be tied to the app that uses them, so they appear under their own executable name. Safari's and Mail's web content therefore shows separately from the app.

## Disk

- `statfs` free space: 17,903,345,664 bytes, identical to `df -k /System/Volumes/Data` (17,483,844 KiB).
- `volumeAvailableCapacityForImportantUsage` (what Finder shows) was 20.0 GB, so about 2.1 GB was purgeable.
- Disk sizes print in decimal units like Finder.
