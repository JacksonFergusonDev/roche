# Changelog

What changed in each release of Roche, for people using it. Add entries under Unreleased as changes land.

## Unreleased

- `rochectl sample` takes a live reading of memory pressure, swap traffic, the top apps by memory and free disk space.
- `rochectl memory` lists apps by memory use, with how much each grew over the last 15 and 60 minutes once the app has been recording.
- `rochectl status`, `rochectl prune` and `rochectl db-path` inspect and maintain Roche's history database.
- `rochectl record` saves samples to a file and `rochectl replay` shows the alerts Roche would raise for them.
