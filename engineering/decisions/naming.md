# Naming deviations from SPEC.md

- The time source protocol is `WallClock`, not `Clock`, because `Clock` is a standard library protocol and a RocheCore type of the same name would shadow it in every file that imports RocheCore.
- Fixture records carry a `kind` field (`memory`, `apps`, `disk`, `bucket`) and the sample's own fields, one JSON object per line. Lines starting with `#` are comments. Synthetic fixtures come from `scripts/make_fixtures.py` (`just fixtures`); recorded ones from `rochectl record`.
- Memory sizes print in binary units (as Activity Monitor does) and disk sizes in decimal units (as Finder does), both labelled GB and MB.
