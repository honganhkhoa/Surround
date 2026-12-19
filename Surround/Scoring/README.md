# Provisional territory scoring

`goscorer.js` is the copy of David J Wu's MIT-licensed goscorer that the
official OGS Goban client vendors as `src/third_party/goscorer/goscorer.mjs`.
That copy is upstream v1.0.0 plus Goban's commit `cbd803a6` (2 April 2025),
which adds a bounds check for boards such as 3×1. It is not the upstream tag
alone, and upstream has changed since.
Upstream: https://github.com/lightvector/goscorer/tree/v1.0.0
The full license is in `goscorer.LICENSE.txt` and ships beside the script.

The only adaptation here is removing the trailing ES-module `export { ... };`
statement so JavaScriptCore can evaluate the script. The scoring algorithm is
Goban's, unchanged. Goban's file, SHA-256: `68ed0f29de29b16cac856195282ed492426a9678dd45f8f2ad175a2cfb898d48`.
Bundled SHA-256: `f6f4d2a8c8b6e21f19fd8d657c55f1f3145c5df612c38528731b409864115328`.

`TerritoryScorer` uses only `territoryScoring` for territory rules during stone
removal. A fresh, local JavaScriptCore context per call prevents shared mutable
runtime state across games or threads. Input and output are plain values; no
web context, downloaded code, or network is involved. The adapter loads the
script from its defining bundle, so it also works in the unit-test bundle,
which compiles the app's sources itself.

Only the app and the unit tests include the adapter, script, license and
JavaScriptCore. The shared game model also builds in the widget and the two
notification extensions, which create a game for every active game they read,
under tight memory limits, and each call here starts a JavaScript virtual
machine of several megabytes. `Game` therefore calls the adapter only under
`MAIN_APP || TESTING`. In the extensions a territory-rules game in stone
removal has no provisional score, and its board no territory squares.

A removal mark on an empty point changes nothing, as on OGS: the web client and
the server's final score count the point as they would without the mark. The
fixtures `game22750MarkedEmptyPoints` (Japanese rules) and
`game22751MarkedEmptyPoints` (Chinese rules) record finished games that show
it. Under territory rules only marks on stones are passed to goscorer, whose
territory does not depend on the others. The board still draws the mark at such
a point in place of a territory square, as the web client does. Prisoners, komi
and handicap remain native. A missing/invalid resource or runtime failure
returns no provisional score rather than the old incorrect approximation; the
existing calculating/absent-score UI applies.

Chinese/AGA area scoring stays on the app's own path, in every target, and
does not use the script. It follows the rule of goscorer's `areaScoring`: a
region of empty points and dead stones belongs to the colour whose living
stones alone touch it, with or without removal marks on its empty points.
Analyze's estimator, stale-result guards and authoritative final scores are
unchanged.

For an update, copy Goban's module and license, since OGS scores with that copy
and not with upstream's, remove only the export statement, update the commit
and both hashes here, and run the territory ownership and GameScoringTests
fixtures. Compare per-point ownership as well as totals. Do not replace
false-eye/seki logic with a local shape heuristic.
