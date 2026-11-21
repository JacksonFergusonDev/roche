# Disk forecast robustness

Question: SPEC.md asks for a Theil-Sen fit over 60 minutes so "one large deletion or copy doesn't dominate". Does plain Theil-Sen achieve that?

Finding: not for a level shift. Theil-Sen resists outlying points, but a deletion is a step: every pair of samples that straddles it gets a biased slope. When the step sits near the middle of the window, about half of all pairs straddle it and the median lands on the biased side. In the `disk-deletion-during-fill` fixture (10 GB an hour fill, 40 GB deletion), plain Theil-Sen reported space as not falling for about seven minutes. A large copy in the same position would show the opposite: a steep fall and a false "full in N minutes" alert.

Decision:

- The **60-minute fit removes steps first**. Any single interval whose change is more than 1 GB and more than six robust deviations away from the median per-interval rate is replaced by the median rate, then Theil-Sen runs on the corrected series.
- The **10-minute fit keeps steps** so it still reacts within two or three minutes to a large download. A sustained download is many consecutive fast intervals, which the short window sees directly.
- Time to full uses the faster of the two falling rates, as SPEC.md says.
- The short fit needs only three samples spanning two minutes; the long fit needs fifteen minutes of samples.

Repeat notifications for the same reason (time to full halving, free space halving below the floor) wait at least 5 minutes; escalating to a stronger reason (forecast to floor to urgent) notifies at once. Without the gap, the download fixture sent four notifications in four minutes.

Revisit if real recordings show the step filter hiding genuine bursts, for example a build that writes 2 GB a minute for a few minutes, which the short window should still catch.
