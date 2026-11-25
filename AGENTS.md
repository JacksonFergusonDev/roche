## Project

Roche is a macOS menu bar agent that warns about swap thrashing and a disk that is about to fill, explains the cause and offers a one-click fix. [SPEC.md](SPEC.md) is the build contract and milestone plan. [PROGRESS.md](PROGRESS.md) says where the build stands. Read both before starting work.

## Git workflow

- Commit and push directly to `origin/main` by default for a single, self-contained change, such as a small bug fix or an edit to `AGENTS.md`. Check the pull request criteria below before choosing this path.
- Commit completed, coherent changes autonomously using conventional commit messages.
- Push the working branch autonomously after each coherent milestone and before ending each development session. The pre-push hook runs during `git push`.
- Do not ask for approval before routine commits, pushes, refactoring, dependency changes, or other development activities.
- Never force-push, rewrite published Git history, delete remote branches, or perform destructive repository operations.
- Never bypass Git hooks, disable CI, remove failing tests, or weaken verification to make changes pass.
- When a commit changes something users can see or do in the app or `rochectl`, add a line for it under **Unreleased** in [CHANGELOG.md](CHANGELOG.md) in the same commit. Write it for users, following the writing conventions below. Leave out internal changes such as CI, tooling, refactors, tests and contributor docs.
- [PROGRESS.md](PROGRESS.md) is the maintainer handoff, not a log. Update it when a milestone finishes, or when current work, unresolved issues or next steps change. Keep longer plans and decisions in `engineering/` and link to them from the [engineering index](engineering/README.md).

### When to use a pull request

- Use a PR when the change needs verification on a GitHub Actions runner beyond what the local hooks cover. Confirm the checks passed for the latest revision before merging to `main`.
- Prefer a PR when you expect several rounds of iteration. Keep the intermediate commits on the branch and squash-merge the finished work into `main` as one conventional commit.
- Use a PR when the change needs a lasting explanation beyond a commit message: the problem, why you chose the approach, and how you verified it.
- Use a PR when the diff is large or the work is complex, even if it has a single goal.

## Verification

- Run `prek install` in a new checkout or when hooks are missing, and `just sync` to set up the Python scripts environment.
- Let normal `git commit` and `git push` run the checks selected by `.pre-commit-config.yaml`. Pre-commit runs formatters and quick checks, commit-msg validates the message, and pre-push runs the Swift build, `swift format lint`, tests and the Python checks.
- Do not run `just ci` or the hook checks manually as a routine step before committing or pushing. Use `just ci` for diagnosing CI discrepancies or when explicitly requested.
- If a hook fails, fix the cause and retry the Git command. If a hook edits files, review and stage the intended edits before retrying the commit.
- Run focused checks during development, for example `swift test --filter ThrashingDetectorTests` or `just ctl sample --json`.
- Claim a manual check from [engineering/manual-checks.md](engineering/manual-checks.md) only after running it, and record the date and macOS version.

## Autonomous execution

- Work through the milestones in SPEC.md without requesting permission at each one.
- Make routine implementation and architectural decisions independently, following SPEC.md. Record decisions that SPEC.md leaves open in `engineering/decisions/`.
- Prefer completed, tested features over partially implemented features.
- Use existing APIs and established solutions rather than reimplementing functionality, but keep third-party dependencies to what SPEC.md allows.
- Escalate only genuinely blocking ambiguities, anything that needs a permission or setting only the user can grant (Full Disk Access, notification permission), or operations that risk irreversible damage.

## Swift code

- Swift 6 language mode with strict concurrency checking; no `@unchecked Sendable` or `nonisolated(unsafe)` without a comment explaining why it is safe.
- Keep logic in `RocheCore` behind protocols so it can be tested with fakes. The `Roche` app target holds scheduling and presentation only. `rochectl` is a thin layer over `RocheCore`; when a command supports `--json`, keep stdout limited to the JSON payload.
- `swift format` (configured in `.swift-format`) owns formatting. Don't hand-format against it.
- Tests use Swift Testing. Tests that write files use a temporary directory and never touch `~/Library/Application Support/Roche`.
- Roche must stay cheap. Don't add polling faster than SPEC.md specifies, never walk directories with `FileManager.enumerator` in sampling paths, and do disk I/O off the main actor.
- When the app shows a value in more than one place (memory pressure, swap rate, free space, a status and the reading it comes from), every place reads it from the same snapshot field, computed once per refresh, so they change together and never disagree. A summary such as a headline or icon must be derived from the values shown beside it, not from a separate or delayed state.
- Never delete user files, force-quit apps or change system settings from code. Destructive fixes are suggestions the user carries out, except the graceful quit button the user clicks.

## Writing conventions

- User-facing text (notifications, menu, settings, README, CHANGELOG) is written for the user: say "you", lead with the answer, keep it short, and use no em dashes.
- Never hard-wrap Markdown. Write each paragraph and list item as a single line and let the editor soft-wrap. rumdl enforces this (`.rumdl.toml`) and its pre-commit hook joins wrapped lines automatically.
