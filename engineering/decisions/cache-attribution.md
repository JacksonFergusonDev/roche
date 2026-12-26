# Cache and tool storage attribution

The growth report answers which folders grew during the window. The cache list also shows folders with one measurement or no growth in the selected window. It uses existing bucket history, ranks the latest measurements from the past 25 hours and omits a folder when its newest sample is missing. Partial or unreadable sizes are lower bounds, and growth requires complete measurements at both ends, except that a folder created inside the window, with nothing in it before, has grown by its whole size. Samples can include APFS clones or hard links, so folder size is different from space a cleanup will reclaim.

OrbStack's default group container and Docker Desktop's container are sized hourly with the existing sizing budget and Full Disk Access checks. Sparse disk image sizing uses allocated blocks. Docker's inspection command supplies the engine's breakdown separately. The displayed prune command names both the context and the builder, keeps entries used in the last seven days, and leaves Docker's confirmation in place. A build cache may share storage with images. OrbStack can also store data outside the default group container if you move it.

Cargo build output is discovered from FSEvents by checking the `target` directory, its cache tag and a neighboring `Cargo.toml`. Roche checks a candidate once per event batch and uses the same bounded sizing queue as other buckets. Add a quiet worktree's target to the watchlist or use `rochectl size <path>` to inspect it immediately. The preview and cleanup commands both scope Cargo's target and intermediate build directories to the measured path. Cargo's shared downloads in `~/.cargo/registry` are handled by Cargo's own age-based maintenance.

Existing stock watchlists pick up the new default paths. Custom watchlists keep their saved entries. The Homebrew path is resolved once at app startup. The uv entries cover the macOS default and the common XDG location. Cleanup guidance uses tool commands instead of removing directories, and the app and CLI only display them.

- [OrbStack sparse disk storage](https://docs.orbstack.dev/faq)
- [Docker Buildx prune](https://docs.docker.com/reference/cli/docker/buildx/prune/)
- [Cargo clean](https://doc.rust-lang.org/cargo/commands/cargo-clean.html)
- [uv cache safety](https://docs.astral.sh/uv/concepts/cache/#cache-safety)
- [Homebrew cleanup](https://docs.brew.sh/Manpage#cleanup-options-formulacask-)
