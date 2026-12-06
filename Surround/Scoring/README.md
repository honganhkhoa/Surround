# Provisional territory scoring

`goscorer.js` is David J Wu's MIT-licensed goscorer v1.0.0, the version vendored
by the official OGS Goban client in `src/third_party/goscorer/goscorer.mjs`.
Upstream: https://github.com/lightvector/goscorer/tree/v1.0.0
The full license is in `goscorer.LICENSE.txt` and ships beside the script.

The only adaptation is removing the trailing ES-module `export { ... };`
statement so JavaScriptCore can evaluate the script. The scoring algorithm is
unchanged. Original SHA-256: `68ed0f29de29b16cac856195282ed492426a9678dd45f8f2ad175a2cfb898d48`.
Bundled SHA-256: `f6f4d2a8c8b6e21f19fd8d657c55f1f3145c5df612c38528731b409864115328`.

`TerritoryScorer` uses only `territoryScoring` for territory rules during stone
removal. A fresh, local JavaScriptCore context per call prevents shared mutable
runtime state across games or threads. Input and output are plain values; no
web context, downloaded code, or network is involved. The adapter loads from
its defining bundle, which is important because the shared game model also
builds in notification extensions, widgets and the unit-test bundle. Each of
those targets includes the adapter, script, license and JavaScriptCore.

Removed empty points remain explicit dame: they are not passed as dead stones,
and their returned territory owner is suppressed. Prisoners, komi and handicap
remain native. Chinese/AGA area scoring, Analyze's estimator, stale-result guards
and authoritative final scores are unchanged. A missing/invalid resource or
runtime failure returns no provisional score rather than the old incorrect
approximation; the existing calculating/absent-score UI applies.

For an upstream update, copy the pinned module and license, remove only the
export statement, update both hashes here, and run the territory ownership and
GameScoringTests fixtures. Compare per-point ownership as well as totals. Do not
replace false-eye/seki logic with a local shape heuristic.
