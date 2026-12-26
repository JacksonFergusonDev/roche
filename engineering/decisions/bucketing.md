# Bucket depth rules

SPEC.md leaves open how deep to cut paths outside the home folder. A bucket should name something a person recognises and could act on, without splitting one cause across many rows.

## Anywhere

- A project artifact folder (`node_modules`, `.venv`, `venv`, `.build`, `DerivedData`, `Pods`, `.gradle`) is a bucket of its own, cut just after that component: `~/Developer/app/node_modules`.

## Inside the home folder

| Path | Bucket |
| --- | --- |
| `~/Library/Caches/<app>/…`, `Containers`, `Group Containers`, `Logs`, `Mail`, `Application Support/<app>` | the third component, for example `~/Library/Caches/com.apple.Safari` |
| `~/Library/Developer/Xcode/<x>/…` | `~/Library/Developer/Xcode/<x>` (DerivedData, Archives, iOS DeviceSupport) |
| `~/Library/Developer/<x>/…` | `~/Library/Developer/<x>` (CoreSimulator) |
| `~/Library/Application Support/MobileSync/Backup/…` | that folder |
| `~/Downloads`, `~/Desktop`, `~/.Trash`, `~/Movies`, `~/Music`, `~/Pictures` | the folder itself |
| `~/.cache/<x>`, `~/.cargo/<x>` and similar tool folders | two components, for example `~/.cargo/registry` |
| other dot folders | the folder itself, for example `~/.npm` |
| anything else | two components, for example `~/Developer/roche` |

## Outside the home folder

| Path | Bucket | Why |
| --- | --- | --- |
| `/Library/<x>/<y>/…` | three components, `/Library/Caches/com.apple.x` | mirrors the home Library rules |
| `/Applications/<name>.app/…` | the app bundle | an app is what you'd delete |
| `/private/var/<x>/…` | `/private/var/<x>` | `vm` (swap, sleep image), `folders` (per-user temp), `log` are each one cause |
| `/opt/…`, `/usr/…`, `/Users/…` | three components, `/opt/homebrew/Cellar` | Homebrew's Cellar and caches separate |
| anything else | two components | |

FSEvents on the data volume reports paths under `/System/Volumes/Data`; that prefix is stripped first. Roche's own Application Support folder and the system's index folders (`.fseventsd`, `.Spotlight-V100`, `.DocumentRevisions-V100`) are ignored, since Roche writes its database every minute and the indexes follow every other change.

Root-owned buckets under `/private/var` and `/Library` usually can't be read without Full Disk Access or root; they are recorded as unreadable with what could be counted.

## Worktrees are one cause (2026-12-25)

Coding agents make many worktrees of one project, each with its own build folder, and their names (`agent-…/target`) say nothing. Buckets under a folder named `worktrees` are still measured one by one, and growth reports combine them into one entry per project, "app worktrees", with their net change. The project is the nearest folder above `worktrees` that isn't hidden or named `local`; when that is your home folder, the tool's folder names it ("codex worktrees"). Reveal opens the `worktrees` folder that grew most, or the worktree folder itself when there is only one. The combining happens after nested buckets are removed, so bytes are counted once. The caches list still shows each Cargo target with its own cleanup command.

Revisit when growth reports show one real cause split over several rows, or unrelated causes merged into one.

## Ignored folders

Roche never buckets or walks cloud storage (`~/Library/CloudStorage`, `~/Library/Mobile Documents`), other volumes (`/Volumes`), the sealed system (`/System`, after `/System/Volumes/Data` is stripped) or the automount points (`/home`, `/net`, `/Network`). Free space on the boot volume doesn't depend on other volumes, and a cloud folder full of placeholders would make the provider download it when read. On 2026-11-21 a walk of the Google Drive folder blocked in `open()` and held up all sizing for over an hour. As a second guard, `SizingWalk` turns off placeholder materialization for its thread (`IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES`), so a placeholder anywhere else fails fast and is skipped instead of being fetched, and it opens with `O_NONBLOCK`. Buckets recorded before this are dropped on restore.

Photos libraries are skipped too: `~/Library/Photos` is ignored, and `SizingWalk` never enters a `.photoslibrary` folder or a `Photo Booth Library`. The sizing watchdog found the Photo Booth one on 2026-11-22, its first day running ([self-recovery.md](self-recovery.md)). Opening one without Photos access waits on the privacy system instead of failing (even `ls` hangs), and on 2026-11-21 a walk of `~/Pictures` stopped all sizing that way. Growth inside a Photos library therefore shows up only as unexplained disk use.
