# Where command-line processes came from

Most memory alerts on the development Mac (7 of the last 11 on 2026-12-26) were led by a compiler or a test binary. A bare executable name can't be traced to anything when several terminals, editors and coding agents run at once, so Roche names the project and the app that started it. `OriginResolver` and `ProjectFinder` in RocheCore hold the rules.

## The app

Walk parents from each process to the nearest one inside an app bundle.

- **Public APIs only.** `proc_pidinfo` with `PROC_PIDTBSDINFO` gives the parent and start time of your own processes. Terminals start shells through `login`, which runs as root and refuses that, so the walk falls back to `PROC_PIDT_SHORTBSDINFO`, which gives the parent of any process but no start time. Without the fallback Terminal and iTerm would never be found (checked on macOS 27.2).
- **Orphans say nothing.** A chain that reaches launchd without passing an app (a detached tmux server, a `nohup` job) names no app. macOS's "responsible process" would sometimes answer, but it's private.
- **Reused pids.** A parent that started after its child has taken over an exited parent's pid, and ends the walk. The sampled process itself is checked against its `ri_proc_start_abstime` from the sample.
- **Bundles inside other files.** A command-line runtime downloaded into an app's `Application Support` folder, or `Python.app` inside a framework, is a bundle nobody thinks of as the app. Roche names it only when nothing further up is an app.

## The project

From the process's working directory (`PROC_PIDVNODEPATHINFO`): the nearest repository, else the nearest folder with a project manifest, else the folder itself. The repository wins over a manifest below it, because a crate or package called `core` says less than the repository's name. A linked worktree's `.git` file points into the main repository, so it reads as "my-app worktree fix-login".

- `/` and the home folder are no project, and a `.git` in the home folder is never one.
- `node_modules` and `.build` belong to the project holding them.
- Build caches, package registries, system folders and unmarked temporary folders say nothing, so the parent's folder is tried instead. This is how a dependency's compiler run under Cargo gets the project that asked for it.

## Several processes

A compiler can be 37 processes. Each is weighted by footprint: one app or project holding 80% of the group speaks for it, one holding half is "mostly", and otherwise the text says "spread over N projects" (counting those with at least 5%, and only when at least half is known) or leaves the part out. Worktrees of one project count as one project. At most the 64 largest processes are read, and the rest count as unknown.

## Cost and permissions

Origins are looked up only for command-line groups among the five on show, and only while the menu is open or memory isn't calm; `rochectl memory` does it for the groups it prints. Each process is read once, keyed by pid and start time. On 2026-12-26 (macOS 27.2, release build, about 480 processes, five groups of 71 processes) the first lookup took 3 ms and a repeat under 1 ms.

Finding a project root only asks whether marker files exist and reads the first kilobyte of a `.git` file. Folders that would prompt without Full Disk Access ([permissions](permissions.md)), cloud folders, other volumes ([bucketing](bucketing.md#ignored-folders)) and network shares are never touched: the folder is named from its path. It all runs on the `Monitor` actor, never the main actor.

## Not part of detection

The engine carries origins beside the app sample and copies them into alerts. They don't change grouping, the repeat rule, replay or backtest. They're an optional field in the stored alert, so older alerts decode and older builds ignore it.

## No new actions

Revealing the project folder in Finder doesn't free memory, and a fourth button would crowd out the three that do something, so the actions are unchanged. Roche never offers to stop the process, or to quit the app that only started it.

Revisit if alerts often come with no origin, or name a project or app you don't recognise.
