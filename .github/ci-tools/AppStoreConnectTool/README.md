# App Store Connect Tool

`app-store-connect-tool` is the dependency-free Swift component behind
`../app-store-release.sh`. It validates release packages, records a read-only App Store
Connect snapshot, builds a review manifest, and publishes an explicitly confirmed manifest.

It does **not** upload a build, select a build, submit for review, or translate text. Release
notes and any optional localized metadata must already be present in the release package.

## Commands

```sh
swift run --package-path .github/ci-tools/AppStoreConnectTool app-store-connect-tool \
  init --version 2.1 --output ../AppStoreReleases/2.1 \
  --locales-config .github/ci-tools/app-store-release-locales.json

swift run --package-path .github/ci-tools/AppStoreConnectTool app-store-connect-tool \
  validate-release --release ../AppStoreReleases/2.1/release.json \
  --locales-config .github/ci-tools/app-store-release-locales.json \
  --output .build/AppStoreRelease-2.1/normalized-release.json
```

Run `app-store-connect-tool --help` for all interfaces. `snapshot` is read-only; immediately
after it, run the metadata-only gate before spending time on screenshot capture:

```sh
app-store-connect-tool validate-snapshot \
  --release .build/AppStoreRelease-2.1/normalized-release.json \
  --snapshot .build/AppStoreRelease-2.1/remote-snapshot.json
```

Only `publish`, `publish-metadata-only` and `publish-delta` mutate App Store Connect. The first
requires an exact `--confirm-version`; the others also require the reviewed manifest or plan
digest.

`inspect-duo-placement` is a separate GET-only diagnostic. Build the tool before
loading credentials, then run the built executable in the documented local
credential process:

```sh
app-store-connect-tool inspect-duo-placement \
  --bundle-id com.honganhkhoa.Surround --version 3.0 \
  --output /absolute/new/path/duo-placement-inspection.json
```

It discovers the ordinary iPhone Duo Asset Library group and image specifications
from Apple's returned catalog, then reads the app's library and any existing
version-localized placements in group order. Outer and inner displays share the
returned per-localization group limit. `IPHONE_DUO` is a display class, not a
legacy screenshot display-type enum. The command creates no remote resources,
does not implement Asset Library publication, and explicitly leaves upload
acceptance and storefront behavior unverified. Missing/ambiguous groups, malformed
specifications and unsafe resource identifiers fail closed. Credentials and key
contents are never included in diagnostic output.

The separate `build-duo-placement-plan` command is offline:

```sh
app-store-connect-tool build-duo-placement-plan \
  --inspection /reviewed/duo-inspection.json \
  --expected-inspection-sha256 REVIEWED_INSPECTION_SHA256 \
  --selected-import /reviewed/import/selected-import.json \
  --expected-import-sha256 REVIEWED_IMPORT_SHA256 \
  --expected-selection-sha256 REVIEWED_SELECTION_SHA256 \
  --output /absolute/new/path/duo-plan.json
```

Run the full private selected-import verifier before planning. The builder also
checks every retained source-binding hash, exact import/selection/inspection
pins, app/locale identity and every framed Duo PNG against the returned opaque
size, MIME and file-size specification. It retains all ten ordered cards per
locale, their original origins and distinct locale/slot/hash reservation keys.
Absent target versions cannot supply localization IDs. Future image/placement
IDs stay unresolved until an authorized executor obtains them.

`DuoAssetLibraryAdapter` only serializes image reservation, `uploaded:true`
commit, processed-image placement and ten-ID ordering bodies. It has no client
or network executor. Commit omits legacy MD5/sourceFileChecksum fields; specId
is processing readback evidence, not a reservation field. Placement eligibility
requires `PREPARE_FOR_SUBMISSION` and the intended specification. Ordering uses
one `orderedPlacements` array for the entire group/localization, with no numeric
position attribute. Upload operations must come from an actual reservation.
Local plans remain unpublishable and do not change capture/widget qualification
or prove Apple write acceptance. An existing placement's `ACTIVE` state does
not prove its image processing metadata; that needs separate image readback.

The separate `DuoPublishingExecutor` implements per-localization execution and
recovery. The established `publish` command invokes it only for a SHA-bound
`selected-lineup` handoff. A plan-only record cannot become a `DuoPublishSet`:
admission requires the full private import-verification receipt, canonical
selection, explicit owner acceptance of the recorded widget evidence limits,
actual editable target/localization IDs and reviewed ordered Duo baselines.
Historical qualification flags remain unchanged. The existing metadata-only and
legacy screenshot routes remain separate.

`build-selected-handoff` is offline. It requires normalized release/snapshot,
selected import/selection SHA pins, evidence-acceptance SHA, integrity-report SHA
and GET-only Duo inspection SHA. It refuses an absent target rather than reuse
source-version IDs or guess what Apple will inherit. Prepare the review-only
packet first; separately authorized target creation and a fresh snapshot are
needed before an exact executable Duo handoff can be reviewed.

The Duo compatibility policy keeps Asset Library as its only writer and reads
both representations. `inspect-duo-compatibility` takes pinned snapshot and Duo
inspection files, reads the existing version's live legacy and placement views,
and compares native-size PNG renditions as canonical sRGB RGBA pixels. It
brackets content reads with both live projections, retains metadata/hash proof
without rendition URLs or downloaded images, and declares
`writePropagationProven: false`. It uses GET only:

```sh
app-store-connect-tool inspect-duo-compatibility \
  --snapshot /review/remote-snapshot.json --expected-snapshot-sha256 SHA256 \
  --inspection /review/duo-inspection.json --expected-inspection-sha256 SHA256 \
  --output /review/duo-compatibility-proof.json
```

An executable selected handoff additionally requires `--compatibility-proof`
and `--expected-compatibility-sha256` on `build-selected-handoff`. The proof must
match the actual editable target's version/localization IDs, snapshot fingerprint,
inspection hash and ordered baselines. A released-source proof cannot qualify a
new target. Missing target/proof produces no executable handoff.

The journal binds both reviewed baselines and the last proven compatibility
checkpoint. The executor derives expected content only from surviving reviewed
images or exact journal-owned desired/backup uploads. Each mutation boundary,
resume, completion and rollback reads both views and fresh remote pixels. Shared
rendition identity, filename, size, dimensions and ordered decoded content must
agree; a present legacy checksum must also agree. A missing checksum is never
reported as verified MD5 equality. Unknown rows, reordered or changed resources
and contradictory content stop. The previous proven projection or identified
owned processing rows may poll boundedly, granting no further write until they
converge. No mutation is replayed because a compatibility view is stale.

API GETs and native-image downloads bypass the local URL cache and request
revalidation. Count-mismatch errors include a sanitized readback containing
ordered resource IDs, hashed content metadata, checkpoint digest and timestamp;
they omit rendition URLs, raw filenames, credentials and upload headers. These
diagnostics do not admit unknown rows or change ownership/content checks. A
later coherent read does not establish the cause of an earlier mismatch.

After exactly one current-epoch journal-verified deletion, a legacy projection
may temporarily retain that deleted row with a changed rendition template,
either in its previous position or elsewhere among the unchanged survivors.
The verifier waits boundedly only when every survivor retains its complete
proven identity, metadata and relative order, and the deleted row retains its
ID, name, checksum, size and dimensions. This projection is never accepted or
saved as a checkpoint. Another mutation requires the normal strict current
graph, native-pixel and stable dual-view proof; unresolved deletion projection
times out without replaying writes. Unknown rows and other drift still stop.

Only the explicitly proven target Duo projection participates in compatibility
comparison. Both full raw views remain in the stored snapshots; released-source,
metadata, unrelated locale and screenshot-set checks stay strict. This also
handles an otherwise-empty aggregate journal with known Duo progress. Local
fixtures qualify the reconciliation policy; actual Apple upload and write
propagation remain verified only during a separately approved publish.

`verify-manifest --manifest FILE` verifies the complete handoff offline. The
public wrapper also supports `publish --manifest FILE --confirm-version V
--confirm-manifest-digest SHA256 --dry-run`. Dry runs load no credentials, create
no journal and send no requests. Actual selected publication requires the exact
aggregate digest in addition to the version. Any supplied digest must match for
legacy manifests too. Those parameters do not replace the owner's approval of
the exact reviewed mutation scope.

It seals full-size PNG backups and image identities, stages and processes all ten
replacement images, then replaces and orders placements. Its recovery strategy
is fixed in the journal: reupload verified backup PNG content, create new
placements and restore the original whole-group order. Existing image assets are
never deleted or archived. Original placement/image IDs are not claimed to survive
restoration. An empty baseline is restored to verified emptiness; smaller
baselines are ordered using their complete backed-up count.

The journal requires an existing handoff directory, exclusive ownership, synced
backup files/directories and synced intent writes before mutation. Response-known
and readback-verified states are separate. Unknown reservations or uploads stop
without blind replay; filename/size alone never establish ownership. Known image
IDs can reconcile lost placement responses, and exact whole-order readback can
reconcile lost forward or rollback ordering responses. Foreign IDs, image changes,
external reordering or persistence failure stop further writes. Verified rollback
creates a checkpoint for resuming the same reviewed set in a new epoch; completed
groups are read back before reuse. Upload URLs, headers and credentials are not
journaled. Mutation requests and upload operations use a single attempt.

The selected-release coordinator queues desired image submissions across locales in round-robin order, with at most ten known processing images across the release. Reserve, PUT, commit, journal persistence and placement reconciliation remain serial under one owner; only Apple's asynchronous processing overlaps. Existing pending image IDs consume window slots after restart and are never reserved or uploaded again. Each polling round checks waiting images once, then waits fifteen seconds; forty rounds without new submissions, readiness changes or completed locales pause at a preserved checkpoint. Ready locales can finish while another locale has a delayed image, but all ten images must pass fresh processing/specification checks before that locale's original placements are changed. Cached readiness only schedules work and never authorizes placement writes.

This queue admits only an exact owned desired image in `UPLOAD_COMPLETE` with a verified reservation and upload, a known successful commit response, and matching request digests, identity, filename, size and category. Unknown mutation outcomes, unexpected or regressed states, terminal processing failure, target drift and rollback retain their existing stop/recovery rules. Single-attempt mutation behavior is unchanged. The queue does not add parallel HTTP writers or bypass either view's native-content proof. Localized notes remain after all screenshot groups complete.

An exact known processing image may receive one separately approved candidate retry through `publish` with all four `--retry-duo-locale`, `--retry-duo-position`, `--retry-original-image-id` and `--retry-source-sha256` confirmations, plus the original version and manifest digest. This recovery command requires every normal set and every other Duo locale complete, and refuses pending rollback. It never deletes or recommits the original. If the original finishes before the new reservation or upload begins, verified original content is preferred. Otherwise a separate durable one-attempt journal records the unchanged PNG's reservation, upload and commit. A schema-2 fence precedes any extra POST; old executors reject it. Missing/lost retry state, rejected requests and unknown outcomes never authorize a second reservation or request replay.

Only exact processed specification, native dimensions, fresh served-pixel equality and stable metadata permit atomic adoption. Original entries remain intact; the sealed candidate journal and explicit binding resolve the desired image consistently in preflight, placement, rollback, completed resume and offline evidence. Ordinary publishing stops while the attempt is pending. After adoption, resume the original approved publication command without retry flags. The retry command itself does not save notes or claim full publication. Another stalled or failed candidate requires a new decision; the tool does not create attempt two automatically. Localized notes retain their existing after-all-screenshots sequence.

This component is tested with injected fixtures, including recovery and existing
legacy retry/rollback compatibility. The current selected capture remains gated;
local execution tests do not establish server write acceptance, storefront
presentation or historical capture qualification. Before any aggregate writes,
the coordinator verifies every actual Duo target and ordered baseline, validates
resume journals and known staged cloud resources, and reconciles exact known
readbacks. A pending rollback is resumed first and stops at its verified recovery
checkpoint before any other group or metadata work. Unknown image reservations
or uploads still stop without blind replay.

For a patch release that changes only localized What's New text, use the dedicated
metadata-only manifest and publisher instead of capturing screenshots:

```sh
app-store-connect-tool build-metadata-only-manifest \
  --release .build/AppStoreRelease-MetadataOnly-2.2.1/normalized-release.json \
  --locales-config .github/ci-tools/app-store-release-locales.json \
  --remote-snapshot .build/AppStoreRelease-MetadataOnly-2.2.1/remote-snapshot.json \
  --expected-source-version 2.2 \
  --output .build/AppStoreRelease-MetadataOnly-2.2.1/publish-manifest.json \
  --review-html .build/AppStoreRelease-MetadataOnly-2.2.1/review.html

app-store-connect-tool publish-metadata-only \
  --manifest .build/AppStoreRelease-MetadataOnly-2.2.1/publish-manifest.json \
  --locales-config .github/ci-tools/app-store-release-locales.json \
  --expected-source-version 2.2 \
  --confirm-version 2.2.1 \
  --confirm-manifest-digest REVIEWED_SHA256 \
  --journal .build/AppStoreRelease-MetadataOnly-2.2.1/metadata-only-publish-journal.json
```

### Delta publication

A new App Store version inherits the previous version's screenshots and notes, and Apple keeps
each screenshot's `sourceFileChecksum` (the MD5 of the file it received). When the version already
exists and is editable, the delta commands change only what differs, so a slot whose file Apple
already holds costs no request at all:

```sh
app-store-connect-tool build-delta-plan \
  --release .build/AppStoreRelease-3.0.1/normalized-release.json \
  --locales-config .github/ci-tools/app-store-release-locales.json \
  --snapshot .build/AppStoreRelease-3.0.1/remote-snapshot.json \
  --duo-inspection .build/AppStoreRelease-3.0.1/duo-inspection.json \
  --screenshots-root ../AppStoreReleases/3.0.1/framed \
  --output .build/AppStoreRelease-3.0.1/delta-plan.json

app-store-connect-tool publish-delta --plan .build/AppStoreRelease-3.0.1/delta-plan.json \
  --confirm-version 3.0.1 --confirm-plan-sha256 REVIEWED_SHA256 \
  --journal .build/AppStoreRelease-3.0.1/delta-journal.jsonl [--locales en-US]

app-store-connect-tool verify-delta --plan .build/AppStoreRelease-3.0.1/delta-plan.json
```

The screenshots root holds `<screenshotConfiguration>/<family directory>/*.png`, already framed and
in name order, plus `iphone-duo-profile/` for the Duo's ten Asset Library images (which needs the
GET-only `inspect-duo-placement` of the same version). `build-delta-plan` is offline: it checks
every file's size against its family or the Duo catalog, compares its MD5 and name with the
snapshot, and prints the writes and uploads the plan needs. `publish-delta`:

- checks the plan's bytes, the confirmed version and every file's SHA-256 before loading anything
  remote, and that the version is still `PREPARE_FOR_SUBMISSION`;
- refuses a set or Duo group that holds anything the plan's baseline or its own journal does not
  know;
- deletes only replaced screenshots (a set holds at most ten), downloads nothing (the previous
  version keeps its own copies), and stages every Duo image before it changes a placement;
- polls processing with one list per set, so iPhone, iPad and Duo processing overlap;
- orders each changed set and Duo group once, and only if its order differs;
- patches only the What's New fields that differ; and
- sends every write once. The JSON Lines journal is synced before each request; a rerun resumes, an
  intent with no recorded outcome stops for reconciliation, and a status Apple returned is a
  refusal that a later run may try again. A reservation whose upload did not finish is deleted and
  made again.

It ends with the same check as `verify-delta`: every set's checksums in order and `COMPLETE`, and
every What's New field. For 3.0.1 the plan found 100 of 450 slots already right; the whole
publication took 1,245 writes and 350 uploads with no retries, and a later plan of the finished
version needs no writes. Publish one language with `--locales` first, check it in App Store
Connect, then run the rest with the same plan and journal.

The public wrapper described below is the supported user-facing entry point. These core
commands document and test its exact contract.

## Offline Mac screenshot review

Use `review-mac-screenshots` for a native Mac capture set. The input is the
existing release mapping. Each screenshot configuration gets its own
`<root>/<screenshotConfiguration>/mac/` folder with opaque, upright PNGs
named `01-home.png`, `02-game.png`, and so on. Keep the same one to ten
ordered filenames and the same pixel dimensions in every folder. The tool
accepts [Apple’s Mac sizes](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/)
of 1280 × 800, 1440 × 900, 2560 × 1600 and 2880 × 1800. It reads the original
captures and leaves them unchanged.

Keep the exporter’s `source.json` next to the `mac` folder. When present,
the review checks the test name, locale, capture configuration, attachment
names and PNG hashes against that file. If the files no longer match, export
the result again to a new directory. Manually prepared PNG sets can still be
reviewed without an export record.

From the app repository, review one language first. Choose the App Store
locale, for example `ja` for the `ja-JP` capture folder.

```sh
swift run --package-path .github/ci-tools/AppStoreConnectTool app-store-connect-tool \
  review-mac-screenshots \
  --locales-config .github/ci-tools/app-store-release-locales.json \
  --screenshots-root /path/to/captures --locale ja \
  --output /path/to/new-pilot-directory
```

This writes only `pilot.json`. To check all mapped languages, omit
`--locale` and choose a new output directory. The complete review yields
`mac-locales.json` for `--locales-config` and `capture-metadata.json` for
`--capture-metadata`. Use the Mac configuration throughout normalization and
manifest building. The manifest checks the Mac platform, desktop display
type, scene order, dimensions, hashes and each locale’s capture folder
against the review. Folder names must be distinct even on a case-insensitive
volume. Run the review again after changes to images or locale mappings,
or if your Mac capture metadata predates schema version 2. Inspect the
screenshots for clipping, wrong languages, personal data and unrelated windows.

The command works without credentials and makes no network requests. It
neither captures screenshots nor creates a Mac listing. It leaves the
existing iOS release wrapper and Duo placement workflow separate. A first
Mac listing still needs its own App Store Connect setup and review.

## Locale configuration

The preferred configuration shape is:

```json
{
  "schemaVersion": 1,
  "bundleId": "com.example.App",
  "platform": "IOS",
  "localizations": [
    { "appStoreLocale": "en-US", "screenshotConfiguration": "en-US" },
    { "appStoreLocale": "zh-Hant", "screenshotConfiguration": "zh-Hant-TW" }
  ],
  "screenshotFamilies": [
    {
      "name": "iphone-6.9",
      "directory": "iphone-6.9",
      "displayType": "APP_IPHONE_67",
      "expectedCount": 10,
      "pixelWidth": 1320,
      "pixelHeight": 2868,
      "allowsMixedOrientations": true,
      "additionalPixelSizes": [
        { "pixelWidth": 1260, "pixelHeight": 2736 },
        { "pixelWidth": 1290, "pixelHeight": 2796 }
      ]
    },
    {
      "name": "ipad-13",
      "directory": "ipad-13",
      "displayType": "APP_IPAD_PRO_3GEN_129",
      "expectedCount": 10,
      "pixelWidth": 2752,
      "pixelHeight": 2064,
      "additionalPixelSizes": [
        { "pixelWidth": 2732, "pixelHeight": 2048 }
      ]
    }
  ]
}
```

`allowsMixedOrientations` is an optional Boolean, enabled only for the public
iPhone family. The first image must match an approved family base size; later
images may use that base or its exact transpose, without mixing hardware
resolutions. Opted-in manifests record `pixelWidth` and `pixelHeight` on every
image and retain a set-level base size. Verification fully decodes each PNG
against its own recorded dimensions. Omitted optional fields preserve the
encoded shape and digest of legacy uniform sets, including rollback manifests.

## Release package

`init` creates the required files for every configured locale:

```json
{
  "schemaVersion": 1,
  "version": "2.1",
  "localizations": {
    "en-US": {
      "whatsNewFile": "localizations/en-US/whats-new.txt"
    }
  }
}
```

Optional version-localized fields are `description`, `keywords`, `promotionalText`,
`supportUrl`, and `marketingUrl`. Optional app-wide localized fields are `name`, `subtitle`,
and `privacyPolicyUrl`. They may be direct keys or
members of `versionMetadata` and `appMetadata`, respectively. `descriptionFile` and
`promotionalTextFile` are also accepted. Top-level `copyright` is optional.

Omitted fields are unchanged for languages already present in the released source listing.
Explicit JSON `null` is conservatively accepted only for `keywords`, `promotionalText`,
`marketingUrl`, and `subtitle`.

For a newly added language, `prepare` requires effective nonempty values for `description`,
`keywords`, `supportUrl`, `name`, `subtitle`, and `privacyPolicyUrl`. Explicit release-package
values take precedence; otherwise, values already present in the reviewed draft are accepted.
For a repeatable release package, specify the first three under `versionMetadata` and the last
three under `appMetadata`. The localized name must contain 2–30 characters, and the privacy
policy must be an absolute HTTP(S) URL.

Validation includes Apple field limits, including the 100-character keyword limit measured
conservatively with Swift's UTF-16 view. This matches App Store Connect's treatment of combining
marks in localized keywords. The capture metadata must list exactly the configured screenshot
locales, devices, scenes, and expected total count. PNG count and dimensions are independently
checked before a manifest can be built. ImageIO must fully decode every single-frame PNG at
the family's approved base size, or its exact transpose when that family explicitly opts in,
with no alpha channel and neutral orientation metadata (`1`). Other hardware sizes cannot be
mixed within a set.
Manifest verification repeats these checks so a file or metadata-only rotation cannot change
after review.

## Credentials and safety

Credentials are read locally from the following environment references and the referenced
private-key file; no credentials or private-key contents are written into an artifact:

```text
ASC_KEY_ID
ASC_ISSUER_ID
ASC_PRIVATE_KEY_PATH
```

The key must be a team API key because JWTs include an issuer ID. Use an app-restricted App
Manager key where available, and keep the `.p8` file outside Git.

Publishing requires `PREPARE_FOR_SUBMISSION` resources. Initial and resumed runs reconcile live
resource IDs, metadata, locale sets, screenshot checksums/processing states, and ordering against
the reviewed baseline, desired manifest, and every journaled operation; unknown drift aborts.
Completed journal entries are never trusted without live read-back.

Before the first DELETE in each screenshot set, every existing image must download and fully
decode. The tool writes and re-verifies a structured backup manifest containing file hashes,
dimensions, alpha/orientation state, original IDs, and order. If any item cannot be backed up,
the replacement stops before deleting anything. If deletion, upload, processing, or ordering
later fails, the tool deletes the partial replacement and re-uploads/reorders the entire verified
backup. If restoration also fails, the error reports both the original failure and rollback
failure. Apple supplies processed PNG renditions rather than original uploads, so a successful
rollback preserves the reviewed visual/order but may produce new resource IDs and file checksums.
A successful rollback records those verified replacement IDs, checksums, and order as a new
journal epoch. A later run can retry from that checkpoint, while any unjournaled or post-checkpoint
asset drift still aborts.

Uploads use Apple's exact byte ranges without a JWT, commit lowercase whole-file MD5 values, and
must read back with `assetDeliveryState` `COMPLETE`. Ambiguous POST failures are never replayed
automatically; inspect App Store Connect and prepare again as directed by the error.

The metadata-only publisher has a deliberately narrower API surface. Its manifest must contain
exactly one `whatsNew` field for every configured locale, no App Info or version-wide changes,
and zero managed screenshot sets. It requires exact source-version, target-version, and manifest-
digest confirmations. When it creates the target version, it sends `versionString`, `platform`,
and the reviewed inherited copyright but deliberately omits `releaseType`. It then waits for
App Store Connect to finish inheriting the source listing and proves that every locale, non-
What's-New field, screenshot family, ordered file name, checksum, and `COMPLETE` state matches
the reviewed source. Inherited resource IDs are intentionally excluded from that comparison
because Apple creates new resources for the copied assets.

Metadata-only snapshots separately capture the live and draft App Info resources. The gate
compares all localized App Info fields, non-state App Info attributes, six category linkages,
and the complete age-rating declaration while ignoring copied App Info/localization/age-rating
resource IDs. Older handoffs without this evidence must be prepared again.

Its only post-creation write is a sparse PATCH whose attributes object contains exactly
`whatsNew` for one existing version localization. There are no screenshot, preview, App Info,
build, submission, or DELETE write routes in this publisher. Each mutation is single-attempt;
an ambiguous result remains pending until a later confirmed run reconciles fresh live state.
A bundle/platform/version-scoped advisory lock serializes distinct handoffs and releases safely
if a process exits. A possibly successful version-creation POST is never replayed automatically;
an exact inherited target may be adopted under its existing journal, otherwise prepare again.

## Verification cost and request evidence

An existing-target publication takes one full entry snapshot and one final snapshot. Completed normal sets use the freshly reconciled entry IDs, checksums, processing states and order; incomplete sets still obtain current scoped state and verified backups before deletion. Duo executors and their exclusive journal locks stay with one invocation, avoiding repeated admission of the same group.

Fresh Duo placement responses retain `include=image` resources. Complete included image metadata replaces individual image GETs; missing resources fall back to exact image reads. Pagination remains same-origin and conflicting resources are rejected. Full app/library/version/localization ownership is checked together at entry and final boundaries, with fresh editable-version checks before affected mutations.

Duo native content is refreshed at entry/resume, before destructive switching, after ordering/before completion, and final verification. Between these boundaries, unchanged pixels may be reused only within the invocation when fresh image ID, complete attributes, revision timestamps and the exact legacy identity/checksum match. Metadata comparisons retain a fresh modern ownership/revision fence. Missing revision/checksum forces a download. A template URL alone never establishes reusable content. Local PNGs are still reread and hashed on every use; only decoding of already verified bytes is reused.

The isolated single-image retry creates no placements and writes no listing metadata. It validates all local recovery journals, freshly checks the affected locale and adopts only the proven one-attempt binding. Unrelated remote groups are validated by the normal publisher's mandatory global entry boundary before listing writes, rather than downloaded before the isolated upload.

Every `publish` and `retry-duo-image` invocation prints the path to a unique `request-metrics-<UUID>.json` beside its journal. It counts actual transport attempts by authenticated read/write, binary upload and image download, plus typed phases, retries, statuses, attempted payload bytes and pacing/transport time. It records no URLs, headers, request bodies, resource identifiers or credentials. Running checkpoints are batched diagnostics and explicitly report their hard-stop loss limits; ordinary success/error reports contain exact process counters. Journals remain the recovery authority, including uncertain writes. Metrics failure after an operation never changes that operation's reported outcome.

Request-budget regression tests cover a fresh ten-image Duo group, completed resume, missing inclusion, delayed processing and isolated retry, using the real HTTP adapter with offline transport. Their ceilings reject repeated release scans or survivor downloads returning unnoticed. The fixtures assume single-page responses and one upload operation per image; real polling, pagination and chunking appear in the metrics rather than being hidden in a fixed estimate. These tests establish local behavior, not Apple processing latency or storefront acceptance.

## Tests

```sh
swift test --package-path .github/ci-tools/AppStoreConnectTool
```

Tests use temporary files and mocked HTTP transport. They never call or mutate App Store Connect.

Authenticated API requests use the observed `X-Rate-Limit` hourly capacity to pace at eighty percent of that advertised rate. This preserves headroom without inferring a reset schedule. The cadence applies to API requests only; anonymous image downloads and upload operations retain their separate transport and headers, even for a same-host upload URL. Bearer authentication is refreshed after pacing, before each API attempt. All native-content, snapshot, ownership and ordering checks remain active.

Retries honor numeric and HTTP-date `Retry-After` case-insensitively. A requested delay longer than thirty seconds returns a sanitized cooldown deadline instead of shortening it or retrying an expired request. HTTP429 without a usable delay returns a minimum sixty-second retry deadline and explicitly leaves the server reset time unknown. The owner must respect the deadline, obtain fresh read admission and reconcile the preserved journal before another full resume. A POST or single-attempt mutation is never automatically retried. Persistent throttling stops the run rather than replaying writes or removing verification checks.
