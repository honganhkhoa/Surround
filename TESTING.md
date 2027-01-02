# Testing Surround

Surround's automated tests are split into three groups:

- `SurroundTests` contains deterministic unit and service tests. These run for every push and pull request and must not contact OGS.
- `SurroundUITests` contains deterministic, offline journeys for iPhone, iPadOS, and Mac Catalyst. Each test launches independently with bundled fixtures and the Debug-only `--surround-ui-testing` argument.
- `SurroundBetaTests` contains live integration scenarios against the isolated OGS beta service. Its separate shared scheme keeps it out of normal test runs; run it only by explicitly selecting that scheme locally or manually dispatching the **OGS beta integration tests** workflow.

The offline UI-test runtime uses a dedicated preferences suite, rejecting HTTP transport, and a no-op WebSocket. It does not use the production or Beta account data and cannot contact OGS.

CI runs the first two groups for every push to `main` and for every pull request. A new push to a pull request cancels that pull request's run in progress, whose results describe a commit the branch has left behind; a run for `main` and a manual run are never cancelled. Only the unit tests on iOS 26 report code coverage. Every other CI build and test passes `-enableCodeCoverage NO`, in the workflow and in `.github/ci-tools/run-ipad-ui-tests.sh`, so the app under UI test carries no coverage instrumentation.

Profile journeys opt into `--surround-profile-content` for populated ratings, active games, and paginated history without changing the screenshot scenes. They cover profile-owner history results, viewer-relative head-to-head results, game/profile route reuse, missing and provisional rating categories, persisted Rank/Rating display, hidden ratings, and dark appearance at the largest text size. `--surround-profile-sections-unavailable` exercises independent section retries while keeping the profile identity, selected rating, and actions available. `--surround-profile-short-history` verifies that a complete history preview does not offer a redundant “See all games” action.

Friendship journeys opt into `--surround-friendship` for three incoming requests and a short action delay. Home's avatar menu and the signed-in user's Profile do not list incoming requests; Messages lists them under Friend requests and counts them in its tab badge. Compact navigation pushes Profile from the avatar menu and returns to Home with Back; sidebar navigation retains a Profile tab. The journeys open request senders through opponent search to cover acceptance, opponent-picker synchronization, both rejection choices and cancellation, removing a friend with confirmation, a sent request surviving profile navigation without enabling duplicate submissions, and incoming-request controls in dark appearance at the largest text size. `--surround-friendship-fails-once` makes the first action for each fixture player fail, exercising retained state and Retry without contacting OGS. Combined with `--surround-friendship-gated-response`, the first response waits for an explicit test-only release. The two failure journeys verify that delivery occurs while the sender profile is closed or after it has reopened with the action still pending, then verify the retained failure and Retry. Existing profile and screenshot fixtures keep their original friends and have no incoming requests unless the friendship flag is present. `--surround-empty-messages` clears the fixture conversations to verify that signed-in users can still open Messages without any threads. The signed-out `welcome` scene verifies that Messages is absent.

In UI-test runs the opponent picker writes one line at each search it starts, `OPPONENT-SEARCH start #<n> query="…"` (subsystem `com.honganhkhoa.Surround`, category `OpponentSearch`). It is a Default line, which a failed step's system log keeps for the whole step; the app's Info lines last only about the step's final minute. Every text typed starts a search, except an empty one and one whose request is still stored. The result list, its spinner and "No players found." carry `opponent.search.results`, `opponent.search.loading` and `opponent.search.empty`, and a hidden element, `opponent.search.state`, reads `query="…" result=<count|none> request=<yes|no>` for the text in the field. The offline fixtures answer before the picker stores the request, so a fixture result comes with `request=yes`. `screen.opponent-picker` sits on the picker's search bar and friends list, not on its stack, from which SwiftUI also gave it to each search state. On December 19, 2026 these lines explained why an iPadOS 18.6 Profile journey had ended four times since mid-November with "No players found." under "Bamboo". The picker started its searches in an `onChange`. SwiftUI runs such an action for at most two changes between two renders, so it skipped the last letters, and logged that the action "tried to update multiple times per frame". The picker now starts each search as the search bar reports the text, outside SwiftUI's change actions; `OpponentSearchTests` types a name while nothing is drawn.

`OGSFriendshipTests` uses stubbed HTTP responses to cover independent friend/invitation loading, malformed entries, partial failures, cached membership preservation, and stale responses arriving across mutations or account changes. An injected monotonic clock verifies the five-second automatic refresh window without sleeping; explicit retries, overlapping subscribers, cancellation, and notification invalidation have separate coverage.

The friendship URL protocol gives each test or independent scenario a fresh identifier. A delayed request from a previous session is cancelled before it can reach the current handler or request log. Replacing a response for the same session keeps the identifier.

In `testEachActionUsesOGSContractAndAcceptsEmptySuccessResponse`, each POST and the explicit list refresh that follows it have separate 30-second deadlines. If either operation fails or takes at least five seconds, the test reports when it subscribed, when the mock received and answered each request, and when the subscriber finished. Times are in milliseconds from the start of the scenario. Two sets of list GETs are expected because a successful POST also triggers an automatic refresh. The other friendship tests keep their five-second waits.

The app reads the account's OGS block list (`me/blocks`; people block from the web client) and shows nothing an ignored player writes to the user: their game chat lines, private conversations and friend requests, and the open challenges of a player whose games are blocked. `--surround-blocked-players <id>[,<id>]` starts an offline run with those players blocked for chat and for games, as if `me/blocks` listed them; the service filters the fixture's own lines, messages and requests, so no fixture leaves them out by itself. `MessagesNavigationUITests/testBlockedPlayersChatConversationAndRequestAreNotShown` launches the game chat scene with the fixture opponent blocked, then Messages with one conversation peer and one request sender blocked, and checks that the others stay. `OGSBlockedPlayersTests` covers the rest with stubbed HTTP responses and a fake socket: lenient decoding, the reads at socket authentication, with the overview and on the web client's `update-blocks` message, a failed read keeping the list, the list stored by account and applied at launch, account change and sign-out, each filter, an unblock bringing game chat lines back and open challenges with their cached players, and a chat's read position holding when a late line is placed before it. Two services on one store stand in for two windows. The list follows the sign-in they share: when another window signs out, or in with another account, a window does the same at once, drops the earlier account's list and any read of it under way, and reads the new account's. A moderator the account ignores is shown only while their superchat is on. From its end they are ignored again in every window, whichever window's connection heard the end; the conversation stays on the end card as it stood at the end, with the user's own reply there, in a window opened after the end too, and goes at Done. A conversation set up while the moderator was still ignored is asked for again when its replay ends with a superchat, also when another window's copy of the superchat reached the cover first, and a closed connection forgets the superchats it heard. As in the web client's chat window, a message the user sends to an ignored player, from the player's profile or from a thread left open when the player was blocked, goes to OGS and shows in that thread; the player's own stay hidden, and a block after an unblock empties the thread as any block does. After a chat reset the replay keeps what was read before it read, also a line that comes only once the chat has stopped waiting for it, and the unread count never goes below zero. Nothing here contacts OGS. The shape of `me/blocks` is the one the OGS Beta server answered in December 2026, which names the announcements flag `announcements_blocked` where the web client's source says `block_announcements`; the app reads either. The `itc` message is taken from the web client's source.

Navigation content layout is centralized in `StackHost`, which a tab's `TabStack` and a presented `AppNavigationStack` both draw, `AppNavigationLink` for direct-view pushes, and `appNavigationDestination` for Boolean pushes. Use these shared entry points instead of applying layout modifiers in individual screens; value links using `StackRoute` are already covered by the stack’s destination builder. Never link to a game’s route by its value, though: a game comes with its page, through `StackRouter.openGame(_:using:)` or `NavigationService`, and `AppRouteTests` fails such a link. The content hosts publish `isVerticalToolbar` synchronously for game controls and backgrounds. Keep SDK-specific toolbar presentation in the shared navigation helpers; `AppNavigationLayout.reclaimsEmptyVerticalBarTopInset` remains the single switch for the optional top-inset reclamation. The Preferred Settings editor journey exercises Boolean editor presentation, a nested rules link, retained edits after Back, and the Create route.

## Reading UI test failures in Actions

The job summary lists UI phases that failed on their first attempt, including ones that a supervised rerun turned green. Each row gives the tests that failed initially, the signals recorded for the phase, the duration of each xcodebuild attempt in seconds and the supervisor's final result. A recovered phase is green. An idle wait is one that XCTest gave up after a minute: it still counted an animation as running or got no answer from the app (see `XCTestAnimationCount` below), or the app's main thread was busy. “Idle stack captured” means there is a call graph for a failed test to inspect in the uploaded diagnostics.

The summary reads `TestResults/*-Diagnostics/status.json` before upload. It omits clean first passes and never decides whether to run or retry a test. Check the individual steps for build, upload and other failures without diagnostics. To read downloaded results, pass the folder containing the diagnostics directories and the runtime, for example `python3 .github/ci-tools/summarize-ui-incidents.py TestResults "iPadOS 26"`.

## Debug and Release view trees

A simulator run, a UI test or a Debug install says something about the app that ships only where the Debug build makes the same SwiftUI view tree as the Release build. Version 2.4 froze on opening one's own game, and only in Release builds. In Game Detail, three animation-diagnostics modifiers sat under `#if DEBUG && MAIN_APP` between an inner `onAppear`, which fills the Active games list, and the modifier outside it that hides the tab bar. Each was a `@ViewBuilder` function with an `if`, so it wrapped the view in conditional content even while switched off, and that reversed the order of the two `onAppear` callbacks. A Debug build hid the tab bar while the list was still empty. A Release build filled the list first and then never left `UITabBarController.setTabBarHidden`. No simulator run, UI test or Debug install on a phone could show it.

So Debug-only code must not add, remove or wrap a view or a modifier. Keep it in closures and functions that build no views, such as an `onAppear` or `onChange` the Release build also has, or a model's method: there it changes values, not the tree. `.github/ci-tools/validate-debug-view-tree.py` reads the sources for every `#if` block whose condition names `DEBUG` or `targetEnvironment(simulator)`. It fails on a block that continues a modifier chain, adds statements to a body that builds views, or declares a view differently by configuration, in one file or across two. CI's `debug-view-tree` job runs it with its tests:

```sh
python3 .github/ci-tools/tests/test_validate_debug_view_tree.py
python3 .github/ci-tools/validate-debug-view-tree.py
```

The blocks that still change a view tree are listed in `.github/ci-tools/debug-view-tree-differences.json`, each with its purpose: UI-test probes, and fixture and capture views that take a production view's place. The check fails when the sources and that list disagree either way, so a new difference needs a reviewed entry and a removed one leaves the list. Each entry also holds a digest of its block's tokens, so an edit inside a listed block fails until `--update` records it in the same change; comments and spacing are not tokens. `--update` rewrites the list and keeps the purposes; `--list` prints every Debug-only block with its class. A journey that passes one of the listed blocks still runs on a tree the Release build does not make there, so remove a block from the tree in preference to listing another. The animation diagnostics are no longer among them: only a build that asks for them compiles them (see [Opt-in animation-stall diagnostics](#opt-in-animation-stall-diagnostics)).

The check reads tokens, not types. It does not see a view held in a local or type-erased value that differs by configuration, a view built for UIKit outside a view-returning declaration, or a flag read at run time. It does not know a view's type from another type either: a function whose result is written as `Text`, or a stored property whose type the source leaves out, is not read as a view. It reports a `.member` line under a watched `#if` wherever the line stands, also where no views are built, and a member written with two types by configuration whatever the types are. A written type is read with everything its brackets hold: `[Text]` and `[Image]` are two types, and a result written as `[some View]` builds views. A function type gives what it returns, at whatever depth it is written: `Box<some View, () -> Void>` builds views, and `((AnyView) -> Void)?` builds none.

Declarations are compared by name, as `Outer.Inner.member`, across every file the check reads. It does not know which target compiles a file, so the app's folder and those of the widget and notification extensions are compared together, and two overloads of one name under two different conditions are reported like two definitions of it. Two declarations that `private` or `fileprivate` keep to two files are two names and pass. So do the members of two such types, wherever each file writes them: an extension of a private type carries no `private` of its own. One of them paired with a declaration that other files see does not pass: in its own file it takes that declaration's place. A block whose own branches declare a view for each configuration is still compared by every name it declares, so listing it does not pass the other half of another of its names: the block that holds that half is reported, and needs an entry of its own. The check does not know which declaration a use reaches, so it passes a declaration whose other half stands under a condition it does not watch, a Debug-only declaration that the compiler picks over one every build has (an overload, or a member of a more specific extension), and a Swift file that a build setting keeps out of one configuration.

Two kinds of block pass that can still make a Debug build behave differently. `--list` prints a view's Debug-only stored and dynamic properties as `state`, and the check does not fail on them: a Debug-only `@State`, `@Environment` or `@ObservedObject` adds no view by itself, but it can redraw its view in Debug builds only. And a watched block inside another watched block is read as part of the outer one, so a `#if DEBUG` modifier inside a type declared under `#if os(iOS) || DEBUG` passes with that block of declarations.

## Opt-in Beta simulator authentication

Debug Beta simulator builds include a local login bridge for preparing a real test account before a UI journey. It is compiled only with `DEBUG`, `OGS_BETA`, `MAIN_APP`, and `targetEnvironment(simulator)`. It is inactive without explicit launch arguments and rejects production origins and offline fixture mode. Release, physical-device, Catalyst, and production app builds omit the bridge. This prepares native authentication; it does not exercise the embedded sign-in form. Use a dedicated simulator and a correctly signed Beta installation.

A host companion launches the app with `--surround-beta-login-bridge <UUID>` and `--surround-beta-login-account <username>`. The app creates a private `tmp/surround-beta-login-bridge/<UUID>/` directory containing `ready.json` with the protocol version, run/account, exact Beta origin/bundle, expiry, and an ephemeral Curve25519 public key. The private key stays in app memory. The host reads a locally provisioned credential internally and atomically writes a mode-0600 `request.json` with version `1`, its base64 raw Curve25519 public key, and a base64 AES-GCM combined ciphertext. The encrypted JSON contains `username` and `password`. Derive the 32-byte key with X25519 and HKDF-SHA256 using the run UUID's UTF-8 bytes as salt and `surround-beta-simulator-login-v1` as shared info; authenticate the UTF-8 string `<UUID>:<username>` as additional data. Passwords are limited to 4,096 UTF-8 bytes; the complete encrypted request is limited to 128 KiB, allowing JSON escaping, AES-GCM, and base64 overhead even for a maximum-length password and a 64-character account name. Both the host and app enforce these limits.

The app accepts one request within 90 seconds, deletes its ciphertext before decrypting, and uses the normal native login path. A fresh HTTP UI configuration and the WebSocket server's `authenticate` identity callback must match the expected account. `result.json` contains only version, run/account, status (`authenticated`, `rejected`, `failed`, or `timeout`), and the booleans `httpAuthenticated`, `webSocketAuthenticated`, and `persistedSession`. A local socket readiness flag alone is insufficient. The host must remove its exact handoff directory after consuming the result. Passwords and tokens must never enter launch arguments, environment variables, logs, attachments, or plaintext handoff files. Plaintext exists transiently in host/app memory; zeroization is not guaranteed.

`--surround-beta-login-probe` verifies a persisted session without a password request. A different existing account is preserved unless the host explicitly passes `--surround-beta-login-replace-account`. Login clears the prior identity before attempting authentication. After timeout or interruption, session state is uncertain: cancelling the existing Combine login subscription does not cancel its underlying HTTP request. Inspect or probe the session before retrying.

The standalone synthetic checks use no Keychain, simulator, or network:

```sh
mkdir -p .build/beta-login-checks/module-cache
xcrun swiftc -D BETA_SIMULATOR_LOGIN_BRIDGE_TESTS \
  -module-cache-path .build/beta-login-checks/module-cache \
  Surround/UITesting/BetaSimulatorLoginBridge.swift \
  .github/ci-tools/tests/BetaSimulatorLoginBridgeChecks.swift \
  -o .build/beta-login-checks/checks
.build/beta-login-checks/checks
```

## Deterministic unit tests

Run `SurroundTests` from Xcode, or select an installed iOS 26 iPhone simulator and run the unit target from the command line:

```sh
simulator_id="$(.github/ci-tools/select-ios-simulator.sh 26 iPhone)"
xcodebuild test \
  -scheme Surround \
  -project Surround.xcodeproj \
  -destination "platform=iOS Simulator,id=${simulator_id}" \
  -only-testing:SurroundTests
```

The simulator helper accepts an iOS major version and an optional exact family of `iPhone` or `iPad`; it defaults to `iPhone`. CI runs the unit target on both the current iOS 26 simulator and the latest installed simulator in the minimum supported iOS 18 major release. The iOS 18 run builds without code coverage, because the iPadOS 18 UI tests of the same job reuse its build.

`StonePlacementSoundTests` checks theme placement/capture assets, prisoner deltas (including legal self-capture), capture-count tiers, separate placement and capture voices, voices that outlast the next move and their cache bank, a clip that comes round while it sounds stopped before it restarts, ended voices that stay ended when the audio clock restarts, a bound on overlapping voices, cancellation when muting, switching theme or leaving the board, the user's committed stone played once with its echo skipped, a stone played in another window only expected, a window one move behind still expecting it, overlapping requests settled each on its own, two requests for the same stone and many for one turn each waiting, a stone that a snapshot showed and an undo took back no longer expected, a stone a snapshot already showed keeping its capture, a withdrawn commit's capture stopped if still due, no stale match after a withdrawn commit, and bounded lazy caching without playing audio. `GameReplayTests` verifies that only successful incremental main-line moves emit `Game.moveApplied`; initial loads, reconnect snapshots, analysis, undo, and scoring stay silent. It also checks that a committed stone follows the game's rules, captures, self-capture and free handicap included, without being registered. `GameControlStateTests` covers the submit path: a stone sent on a connected socket sounds once and its echo plays nothing, a refusal withdraws it, in every window's model of the game, even once the sending screen has moved on, but leaving the game or an answer lost with the connection or timed out does not, so a late echo stays silent, and a pass, a move sent while offline or a game without data commits nothing. A commit in one window reaches another window's model, whose board then skips its own echo, and the table of those models is swept as games come and go. Through an injected recorder it also checks the haptics: a commit plays one impact with its click, the echo plays none, a refusal plays an error after that impact, and a pending stone only prepares the impact. The Simulator plays no haptics, so judge their feel on an iPhone. The same tests drive the voice countdown's announcer through `Game.$clock`, as the game screen does: it says the user's own last seconds but nothing for the clock that ends their turn, skips a byo-yomi period's top number at turn start but says each lost period, one-second ones included, counts a reconnect snapshot's or an overview's clock from now, holds for a second after a commit until the board moves on, even when another window's request is refused, resumes after a refusal, and stays quiet once the move is applied, before the clock starts and after the game ends. `SurroundThemeTests/testOnlyReleasedThemesShipTheirArt` keeps both sound families in their theme's shipping or Debug-only asset catalog. For listening, enable Stone sounds in Settings and use its demo board or a game: your own stone sounds when you submit it, or on release with auto-submit, rather than when OGS echoes it; captures follow placement by about 250 ms and finish even when the next move or a pass comes first, while muting, leaving the board, or switching theme or game stops them.

App Store review tests use isolated preferences, an injected clock and delay, and a fake presenter. `AppReviewPolicyTests` covers eligibility, session lifecycle, cancellation, and requests from multiple windows; `AppReviewGameActivityTests` covers authoritative move and game-finish evidence. Automatic review requests are disabled in OGS Beta, previews, offline UI tests, and screenshot captures. The offline navigation journey verifies the About review link using the root's discarded URL action, without opening the App Store.

### Paid themes and the local store

`SurroundTheme.paid` lists the themes sold one at a time; any Supporter tier includes them all. They ship, together with Flowing Ink, which is free: `SurroundTheme.shipsNextRelease` is on and the art of all four is in `Assets.xcassets`. A paid theme is locked for someone who has neither bought it nor a Supporter tier. With the switch off, the four are Debug-only again and nothing is locked; their art then belongs back in `DebugThemes.xcassets`.

`ThemeStoreTests` covers the rules without StoreKit: the product of each paid theme, entitlements read from StoreKit's records (a tier that StoreKit still lists counts whatever its expiry date, which is how a billing grace period reaches the app; a refunded tier and a refunded or no longer shared theme count for nothing; a theme's purchase is never read as a tier), who may use a theme, which themes are a Supporter's only while the tier lasts, and the theme in use returning to Classic once when it locks again, with the record that Home and the pickers read. A renewal clears that record and does not bring the theme back.

The purchase path itself (loading products, buying, restoring, and the transaction listener) talks to StoreKit and has no automated test: `SurroundTests` runs without a host app, and StoreKit's local test store serves only an app. `Surround/SurroundStore.storekit` is a local StoreKit configuration with the three themes and the four tiers, for trying purchases with no App Store, no network and no real money: choose it under the scheme's Run › Options › StoreKit Configuration, and leave that scheme change out of commits. It needs a Simulator whose iOS matches Xcode. With Xcode 27.2, an iOS 26.5 Simulator ignored the file: products then came from the App Store, and a purchase asked for an Apple Account. `ThemeStoreTests/testTheLocalStoreListsExactlyTheAppsProducts` keeps the file's product IDs in step with the code. The file is a resource of the unit tests only and is not shipped in the app.

Offline UI tests start with no entitlement: a run that passes no `--surround-ui-theme-access` is `free`, and the paid themes are locked in it. `supporter` starts as a Supporter, `owns:<theme>[,<theme>]` as the owner of those themes, and `lapsed:<theme>` on Classic after a tier that included `<theme>` ended. The theme a run starts in (`--surround-ui-theme`) counts as owned, so captures and journeys that set a paid theme keep it. The offline run reaches no App Store, so its prices are the previews' ($2.99 a theme, tiers from $0.49); `--surround-ui-store-unreachable` starts it with no prices at all, as when the App Store could not be reached. `--surround-ui-new-themes` starts the run as an install that was in use before the next release's themes came, so the All themes link counts them as new until All themes is opened. `--surround-ui-purchases-not-allowed` starts it as a device where purchases are turned off.

`ThemePickerUITests` has the journeys for themes that are sold: a locked theme sits after the usable ones, carries a lock and opens its own page from the row (`testALockedThemeOpensItsPageFromTheRow`); All themes lists the person's themes, the Supporter offer and the themes for sale with their price, and opening it ends the count of new themes (`testAllThemesListsYourThemesThenTheOnesForSale`); a Supporter and the owner of one theme see what is theirs (`testASupporterHasEveryTheme`, `testABoughtThemeIsOneOfYourThemes`); after a tier ended, Home says why once in a card and the picker keeps a line (`testHomeSaysOnceWhyAThemeLockedAgain`), and that card and Home's star open their sheets (`testHomesCardAndStarOpenTheirSheets`); from Home's popover All themes opens as a sheet (`testHomeOpensAllThemesAsASheet`); the page of a theme the person can use says "is yours" when it was bought and "comes with your Supporter tier" when only a tier includes it, because that theme locks again when the tier ends (`testAThemesPageSaysWhetherItWasBoughtOrComesWithATier`); where purchases are turned off, no tier, offer, price or buy button is shown and Restore Purchases stays (`testWherePurchasesAreNotAllowedOnlyRestoreIsOffered`); with no prices loaded, a theme's page keeps its buy button disabled, says so and offers Try again (`testAThemesPageSaysWhenPricesCouldNotBeLoaded`); and on iPad, where Settings is a sheet, the row's tiles are 84 pt and All themes is pushed inside the sheet four across (`testSettingsAndAllThemesOnIPad`). The buy and restore buttons themselves do nothing in an offline run, so a restore's own alert and spinner are not covered by a test, and no journey reaches a usable theme's page through a row: `--surround-ui-theme-page <theme>` opens that page at launch, in the sheet a row opens it in.

`SupportSurroundUITests` covers About & Support and Support Surround, the screen with the tiers. About puts the Support card right under Surround, above the links and OGS, and its button leads to the tiers, each one button with its price (`testAboutOffersSupportAndLeadsToTheTiers`). A run that starts as a Supporter is on Tier 2: About thanks them with the tier and its price, and Support Surround marks that tier, offers the others as a change and links to the App Store's subscriptions page (`testASupporterSeesTheirTierAndTheWayToManageIt`). With no prices loaded, About's offer names none and on Support Surround the tiers give way to one line and Try again (`testWithoutPricesTheTiersGiveWayToTryAgain`). Where purchases are turned off, About offers nothing to buy and keeps Restore Purchases (`testWherePurchasesAreNotAllowedAboutOffersOnlyRestore`). Beside the iPad's sidebar both screens use two columns from a width of 700 pt (`testAboutAndSupportUseTwoColumnsOnIPad`). `--surround-ui-tier-waiting <1...4>` starts a run with that tier's purchase waiting for a family organizer's approval: the tier says so and every tier can still be chosen, because the App Store never reports a refusal (`testATierWaitingForApprovalLeavesEveryTierOpen`). Subscribing itself needs a store and has no test.

`DemoGameUITests` covers the demo game: a screen of its own that looks like a game and plays a local one, with a tray to try themes and gameplay settings. It is built from Game Detail's parts (the theme's scene, `GameDetailClockPair`, `BoardView`) and shares nothing with a live game's connection, so nothing in it reaches OGS. Settings' Try it out opens it on the Gameplay tab: a stone waits for Submit, is played, taken back, and the board cleared; turning Auto-submit on plays a stone that was waiting; and a setting's card changes the real setting (`testSettingsOpensTheDemoGameOnItsGameplaySettings`). A locked theme's page opens it wearing that theme without saving it; a theme the person can use becomes theirs at once, and Unlock opens the page of the theme being tried (`testALockedThemeIsTriedWithoutBecomingTheTheme`). On iPad in landscape the tray is a panel beside the board (`testTheDemoGamePutsItsPanelBesideTheBoardOnIPad`). While the demo wears Flowing Ink, the bar holds the game's own look button; each tap is the next of its four looks, saved as in a game (`testFlowingInksLookButtonGoesThroughItsLooks`, which opens the demo with `--surround-ui-demo-game`; a theme after that argument is the theme the demo wears). The board is a canvas, so a Debug UI-test run lays one element over it, `demo.board`, whose value reads `move <n>, <black|white> to play`. The rules are in `DemoGameTests`: the opening position, the clock after a move, an undo or a pause (time away is neither counted nor given back), and what the demo wears: the theme it was opened on, a locked theme that is only tried, a theme a new Supporter can use but has not chosen, and Flowing Ink's looks in turn. Stone sounds, haptics and the voice countdown are not asserted.

The demo arranges itself from its window's size, never from the device (`DemoGameLayout`, with its cases in `DemoGameTests`). A tall window stacks the board over the tray, and where height is tight (a short phone, the Duo's cover screen) the tray is short: smaller tiles, the caption beside an Unlock link, and no note under the settings' cards. A wide window puts the clocks and a panel in a column beside the board, with its themes named; that now includes a phone on its side. Where the toolbar is a rail (`\.isVerticalToolbar`, the Duo), the title goes, and Undo, Clear and the look button are the rail's own items. Unlock has one place in every arrangement (`DemoGameLayout.unlockPlace`): the bar over the full tray, a link beside the tray's caption where the tray is short or the toolbar is a rail, and the panel elsewhere. In Book the column is the leading screen and the board the trailing one, with nothing in the fold; in Book on its side the game is above the fold and the panel below.

The demo belongs to its window, not to the screen that opened it (`DemoGameCoordinator` on `NavigationService`). A screen that opens it can be built anew when the Duo switches between its displays or turns, and a cover presented from that screen would go with it. Settings' Gameplay group, a theme's page and the window's root are hosts (`demoGameHost`, `demoGameWindowHost`): the topmost host the person can see presents the demo, and when it goes the next one presents it again with the same game, tab and theme. Pages pushed inside the demo are not kept. A host records where it sits (`DemoGamePresenter`, with its cases in `DemoGameTests`): a tab keeps its stack mounted while another tab is selected, so a host there is passed over, and a sheet is above every tab, so its hosts come first. `testSettingsOpensTheDemoWhileAThemesPageIsLeftOpenInAbout` leaves a locked theme's page open under About, opens the demo from Settings, closes it back onto Settings, and then opens the page's own demo. It runs on iPad, where Settings is a sheet over that tab, and on a Duo set to `open-wide` (`TEST_RUNNER_SURROUND_DUO_POSE`), where Settings is another tab.

Two more Duo journeys are opt-in and skip everywhere else. `testTheDemoGameFitsTheDuosPose` checks one pose, set on the Duo before the run: `TEST_RUNNER_SURROUND_DUO_POSE=closed-portrait|closed-landscape|book-wide|book-tall|open-wide|open-tall`. `testTheDemoGameStaysOpenWhileTheDuoChangesPose` starts on the cover screen, upright, opens the demo from Settings, plays a stone, and then waits for `TEST_RUNNER_SURROUND_DUO_POSES=<n>` pose changes by the operator, printing `DEMO_DUO waiting for pose change <n>` before each; after each the demo must still be open with its stone and its tab.

An open ends the demo with whatever else covers the window. The demo's request is its window's, so a host that stays, the window's root included, would present it again over the linked game: the request ends as the window starts to be cleared. A layout change keeps the demo and its normal host selection (`DemoGameTests`).

## Offline iPhone UI tests

The `iphone-navigation-ui-tests` CI matrix runs targeted journeys on iOS 26 and the minimum supported iOS 18, in three test steps. The first runs eight. The compact account journey checks the avatar menu’s Profile push and Back navigation without an extra tab, removal of Friend requests from the menu and own Profile, Settings, and logout. It intentionally skips iPad and Mac Catalyst, where account navigation uses the sidebar. Two check that Messages stays available with an empty inbox and disappears when signed out. Another, `SurroundUITests/testALinksGameTakesThePlaceOfGameHistory`, opens two links over Game history: one to a game that can't be loaded, whose page must take Game history's place and say so, and one over a finished game, whose place the link's game must take. `SurroundUITests/testAFailedLinkedGameGoesWithBack` checks that a linked game's page hides the tab bar while it loads and after its load failed, which only an iPhone before iOS 27 can show, and that Home shows the bar again after Back. `SurroundUITests/testTheGameInAnotherTabStaysOpenAfterALink` checks that a game you watch in Public games stays open there, without the tab bar, as a link opens one of yours on Home. `GameContinuityUITests/testALongChatKeepsItsPlaceAcrossNativeRotation` turns the phone with a long chat open (see the chat checks below). The last, `SupportSurroundUITests/testASheetOverSettingsKeepsItsPageWhileTheAppIsAway`, leaves the app with a second sheet open over Settings (see the note on New game's journey below). Each test selects portrait orientation on iPhone. The second, "Run game control and own-game freeze tests", runs the own-game freeze regression below at four cycles and ten journeys of the in-game control in a phone's bars. These are `SurroundUITests/testCompactBottomBarKeepsActiveGamesBeforeTheModes`, `GameControlUITests/testTheControlNeverHidesAnalyzeOrChat`, `GameControlUITests/testAtTheLargestTextSizeAHoldOpensThePopover`, `GameControlUITests/testAHoldThatTheAppSeesLateOpensThePopover`, `GameControlUITests/testTheControlOpensAfterActivitysRowLeftAWatchedGame`, `GameControlUITests/testALinkClosesWhateverCoversTheWindow`, `GameControlUITests/testTheControlOpensInAGameThatComesAsItsPageSlidesIn`, `DemoGameUITests/testGameTakesTouchesAfterLinkOverLockedThemeDemo`, `DemoGameUITests/testGameTakesTouchesAfterLinkOverHomeAppearanceDemo` and `DemoGameUITests/testGameTakesTouchesAfterLinkOverHomeAllThemesDemo`. The third, "Run Activity bar tests", runs the whole `ActivityBarUITests` class (see the Activity bar's journeys below): on iOS 18 and 26 a phone runs fourteen of its journeys, the bar's, its status and the keyboard's, and skips seven, the iPad's, the Duo's and the iOS 27 minimized bar's; the Mac's four build only for the Mac.

```sh
simulator_id="$(.github/ci-tools/select-ios-simulator.sh 26 iPhone)"
result_label="Local-$(date +%Y%m%d-%H%M%S)"
mkdir -p TestResults
xcodebuild test \
  -scheme Surround \
  -project Surround.xcodeproj \
  -configuration Debug \
  -destination "platform=iOS Simulator,id=${simulator_id}" \
  -parallel-testing-enabled NO \
  -only-testing:SurroundUITests/ProfileUITests/testCompactAccountMenuPushesOwnProfileAndOpensSettings \
  -only-testing:SurroundUITests/SurroundUITests/testMessagesNavigationIsHiddenWhenSignedOut \
  -only-testing:SurroundUITests/SurroundUITests/testMessagesNavigationRemainsAvailableWithoutThreads \
  -only-testing:SurroundUITests/SurroundUITests/testALinksGameTakesThePlaceOfGameHistory \
  -only-testing:SurroundUITests/SurroundUITests/testAFailedLinkedGameGoesWithBack \
  -only-testing:SurroundUITests/SurroundUITests/testTheGameInAnotherTabStaysOpenAfterALink \
  -only-testing:SurroundUITests/GameContinuityUITests/testALongChatKeepsItsPlaceAcrossNativeRotation \
  -only-testing:SurroundUITests/SupportSurroundUITests/testASheetOverSettingsKeepsItsPageWhileTheAppIsAway \
  -test-timeouts-enabled YES \
  -default-test-execution-time-allowance 300 \
  -maximum-test-execution-time-allowance 300 \
  -resultBundlePath "TestResults/SurroundUITests-iPhone-${result_label}-Navigation.xcresult"
```

The game control step selects its journeys the same way:

```sh
TEST_RUNNER_SURROUND_UI_OWN_GAME_NAVIGATION_CYCLES=4 xcodebuild test \
  -scheme Surround \
  -project Surround.xcodeproj \
  -configuration Debug \
  -destination "platform=iOS Simulator,id=${simulator_id}" \
  -parallel-testing-enabled NO \
  -only-testing:SurroundUITests/SurroundUITests/testCompactBottomBarKeepsActiveGamesBeforeTheModes \
  -only-testing:SurroundUITests/SurroundUITests/testOwnGameNavigationAndSwitchingRemainResponsive \
  -only-testing:SurroundUITests/GameControlUITests/testTheControlNeverHidesAnalyzeOrChat \
  -only-testing:SurroundUITests/GameControlUITests/testAtTheLargestTextSizeAHoldOpensThePopover \
  -only-testing:SurroundUITests/GameControlUITests/testAHoldThatTheAppSeesLateOpensThePopover \
  -only-testing:SurroundUITests/GameControlUITests/testTheControlOpensAfterActivitysRowLeftAWatchedGame \
  -only-testing:SurroundUITests/GameControlUITests/testALinkClosesWhateverCoversTheWindow \
  -only-testing:SurroundUITests/GameControlUITests/testTheControlOpensInAGameThatComesAsItsPageSlidesIn \
  -only-testing:SurroundUITests/DemoGameUITests/testGameTakesTouchesAfterLinkOverLockedThemeDemo \
  -only-testing:SurroundUITests/DemoGameUITests/testGameTakesTouchesAfterLinkOverHomeAppearanceDemo \
  -only-testing:SurroundUITests/DemoGameUITests/testGameTakesTouchesAfterLinkOverHomeAllThemesDemo \
  -test-timeouts-enabled YES \
  -default-test-execution-time-allowance 900 \
  -maximum-test-execution-time-allowance 900 \
  -resultBundlePath "TestResults/SurroundUITests-iPhone-${result_label}-GameControl.xcresult"
```

The Activity bar step selects its class:

```sh
xcodebuild test \
  -scheme Surround \
  -project Surround.xcodeproj \
  -configuration Debug \
  -destination "platform=iOS Simulator,id=${simulator_id}" \
  -parallel-testing-enabled NO \
  -only-testing:SurroundUITests/ActivityBarUITests \
  -test-timeouts-enabled YES \
  -default-test-execution-time-allowance 300 \
  -maximum-test-execution-time-allowance 300 \
  -resultBundlePath "TestResults/SurroundUITests-iPhone-${result_label}-ActivityBar.xcresult"
```

CI runs the same selections through `.github/ci-tools/run-iphone-ui-tests.sh`, which also runs locally, from the repository's root. It builds once, and then runs each step on a booted simulator under the supervisor described for the iPad suite below:

```sh
.github/ci-tools/run-iphone-ui-tests.sh build "$simulator_id" "iPhone-${result_label}"
.github/ci-tools/run-iphone-ui-tests.sh navigation "$simulator_id" "iPhone-${result_label}"
.github/ci-tools/run-iphone-ui-tests.sh game-control "$simulator_id" "iPhone-${result_label}"
.github/ci-tools/run-iphone-ui-tests.sh activity-bar "$simulator_id" "iPhone-${result_label}"
```

Substitute `18` in the simulator selection to reproduce the minimum-OS selection. CI uses `macos-26` for iOS 26 and `macos-15` with Xcode 26.2 for iOS 18. Each job builds once, without code coverage, and runs without parallel test workers. Each test step first boots the simulator if it is shut down and waits for the boot, and `xcodebuild` then leaves it booted: the job's first test step waits for the one boot, and the later steps find it done. `xcodebuild` shuts down a simulator that it had to boot, so each step used to boot it again: in a hosted run of November 30 an iOS 26 iPhone step reached its first test 151 to 173 seconds in, against 30 to 80 on an iPad lane, whose keyboard helper boots the simulator once. A booted simulator also lets the supervisor read its log at once after a failure. The wait counts in the step's deadline and is limited to five minutes, which the longest of 429 first boots on hosted iPad lanes from November 13 to 30 stayed under (297 seconds); after it `xcodebuild` waits for the boot itself. On GitHub's runners the step also switches off the booted simulator's push service, beside `xcodebuild`'s start (see the keyboard helper below). The build phase does not boot the simulator, because a hosted runner has no processor time to spare for a boot beside a build: in a hosted run of November 30 the build phase started the boot and built meanwhile, and the iOS 26 build, at most seven and a half minutes in 58 earlier jobs, was not finished at its fifteen-minute limit. Every phase of the script, the build first, checks each step's selected test declarations, so a renamed or moved test stops the build step: `xcodebuild` accepts a selector that matches nothing and passes after running no test. Each test step runs `xcodebuild` under `.github/ci-tools/supervise-ipad-ui-test-part.py`, as the iPad steps below do: the supervisor interrupts the step four minutes before its limit, so the result bundle and the failure evidence are saved, and it can rerun a failed test once under the conditions below. The navigation step allows five minutes per test and thirty-three for the step, interrupted at 29. The game control step allows fifteen minutes per test and forty-five for the step, interrupted at 41, and runs whether or not the navigation step passed. Each limit holds its step and one rerun of the step's longest journey at the slowest a hosted iOS 26 iPhone ran them, from November 20 to 30, and the navigation step from December 25 to 27. That step took up to 18 minutes with six journeys, its wait for the boot included, and the long chat journey up to five; the second sheet's journey and the one of a game that stays open in its tab came after that and take half a minute and about 20 seconds on a local simulator. The game control step took 17 minutes at the median and up to 23, and the own-game freeze regression nine and a half at the median and up to eleven and a half; with the five journeys that had joined it by then the step took 16 to 19 minutes on iOS 26 from December 27 to 29, and two journeys came after that, the one of a hold that the app sees late and the one of a linked game that comes as its page slides in, which take up to 18 and 27 seconds on a local simulator; the Activity bar step took up to 19 minutes, and its journeys about one each and up to three and a half. On a local iPhone simulator the game control step's journeys take a little over six minutes on iOS 18.6 and a little over eight on 26.5, the own-game freeze regression 140 and 205 seconds of them. The Activity bar step allows five minutes per test and thirty for the step, interrupted at 26, and runs whether or not the steps before it passed. Its journeys take about two and a half minutes on a local iPhone simulator on iOS 18.6 and three on 26.5, the longest of them, the bar's Withdraw and its result, about 30 seconds; five minutes per test hold the slowest of them on a hosted iOS 26 iPhone, three and a half minutes, with room for one of XCTest's one-minute waits for an app to settle. The build step has fifteen minutes and the job 133: the sum of its step limits, and ten minutes for checkout, setup and upload. On November 24 hosted runners took 9 minutes for the Activity bar step on iOS 18 and 17 on iOS 26, and 43 and 56 minutes for the jobs. Each step writes its own result bundle, retained for fourteen days in `surround-iphone-26-navigation-test-results` and `surround-iphone-18-navigation-test-results`. This targeted lane does not run the full iPad journey suite or test Duo device poses.

Select `-only-testing:SurroundUITests/SurroundUITests/testOwnGameNavigationAndSwitchingRemainResponsive` for the native iOS regression of the own-game layout freeze fixed in `8f18885`. It keeps the normal offline navigation shell mounted, with the live-game banner fixture, while the tab bar hides and shows again and again. Each cycle opens own correspondence game 26268398 from Home, opens the in-game control's popover with `openGameControlPopover` and switches in place to 26268399, goes Back, opens the live game 26268404 from Home and goes Back, then opens finished game 26268397 from Home's Game history and goes Back twice: three opens, each a hide, a switch, and four Backs. Twenty cycles run by default, split between native portrait and landscape orientations. Every step has a ten-second wait, and Back must leave Game Detail with a real Home transition. Home's rows are reached by slow, bounded drags of Home's own content inside its viewport, which starts at Home's top, since nothing floats over it, and ends above the bottom chrome, a tab bar, the Activity bar or a docked keyboard, and are tapped at their centre by position: on an iPad in landscape, XCTest sends an element tap on a row that crosses the window's edge unrotated, and it lands elsewhere. A failed check keeps a screenshot and the accessibility hierarchy. Progress markers identify the last completed cycle and phase, and the state the control should show, for host-side hang triage. After each Back to Home, within ten seconds, Home's Activity bar, or the Now section on an iPad with its sidebar shown, must show what the control's state (below) leads with: 26268404 on your move in the chip state and on the opponent's in base, the live challenge in the dot state, and in the outage that game's lead saying Reconnecting to OGS, or the bar's Can’t reach OGS; the Now section says the outage in its status row, above the game's row. No game may show a bar, as the bar's Debug element (`activity.bar.state`) says, and by the end Home must have shown all four states. Each check reads one snapshot, and together they add 8–12 seconds a cycle. On the Duo every cycle keeps the pose Device Hub set: the journey takes its orientation from the window at launch, telling XCTest when it is landscape, skips the midway turn, reads no countdown from the control on the rail, whose native item speaks no time, and in the wide poses, where a game hides its navigation bar, taps the Back the game draws itself (`game.back`).

The journey always launches with two Debug drivers. `--surround-fixture-clock-ticks` gives both players of game 26268404 30 minutes at launch and then ticks every fixture clock each second, so in the chip state the chip's label, which speaks its countdown, differs between two reads 2 s apart. `--surround-game-control-cycle on-disappear` steps the fixture to the next of four states each time a Game Detail screen leaves: the chip (26268404 on your move), base (on the opponent's move), a dot (the opponent's move and a live challenge received) and an outage (your move, every window's socket `.reconnecting`). A cycle closes three screens, and three and four share no factor, so over any four cycles every open meets each state once, and the three games cross every form of the control and its absence: the correspondence games, which have the picker, show the chip or base, the live game base or the dot, and the finished game, which has no picker, the chip, the inbox or no control. Each open checks the state its control first drew, which Debug builds expose as the value of `game.control.firstState`. Before an open that meets the outage the journey waits 3 s on Home, so the game's title slot holds the status from its first frame, during the hide; the fixture ticker ignores the socket, so the outage doesn't check ticking. The driver steps once for each screen, and two faults make it step once more: a Game Detail pushed by mistake, which closes too, and a game whose board goes before its screen, so that the page slides away blank, shows Loading game… or is built a second time on the way, as at each Back on iOS 18 until December 2026. The journey's check of Home then fails and says that Home shows the next state. For a board that went early the driver also logs `GAME-CONTROL-CYCLE a game's board left before its screen`. The board here is `SingleGameView`, everything between the bars. A page that goes too early together with its whole screen takes one step only, so the journey doesn't notice that. With `TEST_RUNNER_SURROUND_UI_GAME_CONTROL_CYCLE=on-appear` the state steps as each screen first shows its content instead, inside the hide itself, after the bar's first pass. Nothing is posted, so devices run the drivers as simulators do. Each step logs `GAME-CONTROL-CYCLE <state> services=<count>` under subsystem `com.honganhkhoa.Surround`, category `GameControlCycle`.

`TEST_RUNNER_SURROUND_UI_OWN_GAME_NAVIGATION_CYCLES` selects 2–100 cycles (default: 20). A cycle takes about a minute on a local simulator and twice that on a hosted runner, so CI's iPhone and iPad lanes run 4, which meet every state at every open once. `TEST_RUNNER_SURROUND_UI_MAIN_THREAD_WATCHDOG=1` adds `--surround-main-thread-watchdog`, which works in any Debug launch, on a device too: a timer on the main queue beats every 100 ms, a timer on a queue of its own checks the last beat every 100 ms, and each gap of 250 ms or more logs `MAIN-HANG <ms> ms at <s> s`, counting seconds from the watchdog's start, under category `MainThreadWatchdog`. A gap that lasts also logs `MAIN-HANG <ms> ms at <s> s, ongoing` once a second, so a freeze leaves a record even when the app never recovers; gaps in the first seconds after launch are usual. `TEST_RUNNER_SURROUND_UI_FORUM_224_CONTROL=<low>,<high>` adds `--surround-forum-224-control`, the regression's positive control: version 2.4's compact bottom bar comes back, alone in the bar in compact portrait outside Zen, and its item shows by the height Game Detail has spare, as 2.4's did. Hidden, it shows once `<low>` points are spare; shown, it stays while any are. Its last decision is what `onChange` recorded, which never runs inside the tab bar's animated hide, so a hide that starts hidden and leaves between `<low>` and `<high>` spare, `<high>` being `<low>` plus the bar's height, never finishes its layout and freezes the app. It logs each new reading in its first 200 passes, then every thousandth pass, as `FREEZE-CONTROL pass <n>: spare <pt> pt…` under category `FreezeControl`, saying when the reading lies between the two. A device's band comes from two runs: `9000,9052` keeps the item hidden and reads the spare with the tab bar still up and after it hides, and `0,52` keeps it shown, which after the hide reads the spare less the bar's height. A `<low>` between the first two readings, with `<high>` that plus the bar's height, should hang: on the iPhone 18 Pro simulator, iOS 27.2, the readings were 273, 322 and 270 pt, and `300,352` hung. A malformed band fails the journey before it launches. `TEST_RUNNER_SURROUND_UI_OWN_GAME_NAVIGATION_WINDOW=375x548` runs every cycle, in portrait, in an iPad window of that size, which the journey sets with the window's resize grabber and gives back full size in teardown. Without it an iPad run asks for a full-size window at launch: iPadOS 27 can open the app in a floating window whose edges take a drag near them as a resize. `TEST_RUNNER_SURROUND_UI_SUPERCHAT_MIDWAY=1` raises the moderator cover midway (see the cover's journeys below). The test uses only bundled fixtures and does not simulate Duo poses; native Closed/Book/Open continuity still needs its own audit.

## Offline Duo sidebar test

On iOS 27 phones, the root navigation uses an owned `UITabBarController` so the Duo sidebar can show native Surround/OGS groups and overlap every destination. Hosting controllers remain stable across compact and regular layouts. UIKit receives the full window, including the keyboard region, so its tab bar stays behind a software keyboard. The window's own SwiftUI host tracks no keyboard, on iPads neither; each tab's host keeps its screens clear of one. Shared navigation content ignores horizontal container safe areas and restores horizontal padding measured from the enclosing window's safe-area guide. Titles and toolbars retain UIKit's layout; this modifier leaves vertical content insets and keyboard avoidance unchanged. Presented stacks keep their own layout. Padding must not depend on safe-area geometry measured from that same modified content, which can oscillate at pixel boundaries during native sidebar layout. Game screens forward tab-bar visibility through `appTabBarHidden(_:)`.

Start an iPhone Duo simulator in Open pose, then run the focused offline journey with its UUID:

```sh
TEST_RUNNER_SURROUND_EXPECT_DUO_SIDEBAR=1 xcodebuild test \
  -scheme Surround \
  -project Surround.xcodeproj \
  -configuration Debug \
  -destination "platform=iOS Simulator,id=${simulator_id}" \
  -parallel-testing-enabled NO \
  -only-testing:SurroundUITests/DuoSidebarUITests \
  -resultBundlePath "TestResults/SurroundUITests-DuoSidebar.xcresult"
```

The journey checks both group headings, a stationary Public games card while the sidebar opens, grouped Settings/About/Web destinations, and automatic dismissal after selection. It asserts the owned container exists. Without the expectation flag it skips unsupported devices and a collapsed Duo; an explicitly expected Open run fails when its sidebar toggle is missing. Xcode passes `TEST_RUNNER_SURROUND_EXPECT_DUO_SIDEBAR=1` to the test runner as `SURROUND_EXPECT_DUO_SIDEBAR=1`. Verify that the Open result contains an executed test. It does not change folding poses. Separately verify content space and board-edge taps beside the game's vertical toolbar, and exercise selected destinations and pushed game state through Closed, Book, Open, and rotation without relaunching. Debug launches with `SURROUND_DUO_SIDEBAR_DIAGNOSTICS=1` report hosting bounds, safe areas, the closed baseline, and the measured sidebar delta.

`testHomeGameReopensAfterSidebarHomePopsIt`, in the same suite, opens Home's fixture game, chooses the sidebar's Home over it, and opens the game again. Choosing the selected destination makes UIKit pop that tab's stack by itself, and the container closes the drawer before that pop (`shouldSelectTab`). Closed after it, the drawer's layout left the game's route set with no screen, and neither the game's card nor its Activity bar item opened the game. The same expectation flag and skips apply.

`AppReviewPresentationUITests` launches a production `AppReviewScene` around the offline MainView, with dictionary-backed review history and an empty marketing version that prevents system requests. It checks coordinator forwarding, Home visibility through a game push and Back, local pending presentation blocking, and inactive retained tabs. Run it on an iOS 27 phone to exercise the owned hosting boundary.

`DuoProfileSidebarUITests` exercises Home's sidebar selection of the own Profile tab and Home → game → opponent avatar → pushed Profile. Open runs check repeated native sidebar opening/closing over stationary profile content and a responsive return to Home or the originating game. The pushed route checks repeated entry/Back and retained board state in Closed as well. Add `-only-testing:SurroundUITests/DuoProfileSidebarUITests` to the command above; the same strict Open expectation flag applies. Back resolves the visible control, including the Duo's vertical toolbar.

`ThemedScreensUITests` has two journeys for a hang on the closed Duo, whose bars are vertical: `testGameHistoryOpensFromAScrolledHomeAndGoesBack` and `testGameHistoryOpensFromAScrolledProfileAndGoesBack`. With a theme that shows scene art, pushing Game history from a scrolled Home or Profile, or going Back to Home from a scrolled Profile, never finished its layout while those screens drew their own large title. There the system now draws the title and the line under it, in the theme's ink over a halo (`SurroundTheme.drawsSceneLargeTitle`). Run both on a Duo simulator in Closed to check the hang; they need no expectation flag. Other phones run the same steps with the scene's own title. Before iOS 26 these screens have an inline title only, and both journeys skip. The open Duo, which has no avatar menu, skips the Profile journey; on any other phone a missing avatar menu fails it. Each journey collapses the bar with a slow, held drag before its tap and, except on the open Duo's Home, fails if the screen is still at its top: a push from a shown bar never hung. A hang shows as every step after the tap timing out.

`SidebarKeyboardUITests` opens a private conversation through the Messages inbox in MainView. It requires an actual docked software keyboard, records composer/container/tab-bar geometry and screenshots, and preserves an unsent draft. It records keyboard dismissal when the conversation gesture or system control supports it; otherwise it records `keyboard-dismissal-unavailable` without claiming dismissal coverage. Use `TEST_RUNNER_SURROUND_EXPECT_OWNED_TABS=1` for the owned shell and additionally `TEST_RUNNER_SURROUND_EXPECT_DUO_SIDEBAR=1` for Duo Open. `TEST_RUNNER_SURROUND_SIDEBAR_KEYBOARD_ORIENTATION=landscape` selects landscape; otherwise it uses portrait. Disable hardware keyboard attachment on the selected simulator before this diagnostic. Compare the same journey against clean HEAD; a standalone message-thread fixture does not exercise the main shell.

## Offline iPad UI tests

On iPadOS 18 five biography journeys wait up to 180 seconds for the first text inside the full About web view. They cover player and game links, an unavailable game, the external browser, and sanitization in light and dark modes. On iPadOS 26 only the dark sanitization journey at the largest text size uses this wait. The container can appear long before WebKit starts its content process. A wait of ten seconds or more leaves a `[Biography]` timing in the log and a “Slow biography load” attachment. A blank page leaves a screenshot and hierarchy. Once text appears, the original link and label deadlines apply.

On iPadOS 26 and later, `SurroundJourneyUITestCase.launchApp` restores a full-size window in either orientation. A 375 × 486 window persisted across portrait and landscape launches in CI. A journey that resizes the window should capture its full frame first and use `growWindowBack(to:in:)` before quitting, including on failure. A double tap alone can leave the smaller size saved. Check the window again after rotation if the next step requires full size.

The five initial Messages history tests pass `restoreIPadWindow: false`. They measure the opening layout at the actual window width before any gesture can change it.

The shared iPadOS and Mac Catalyst journeys cover top-level sidebar navigation including the own Profile entry, an empty Messages inbox, signed-out navigation without Messages, opening the bundled fixture game, switching active games through the toolbar popover, and entering and leaving Zen mode. Game Detail uses native toolbar controls and retains the draft, selected analysis position and tools when a panel closes. On iPhone and iPad, opening Chat or Analyze replaces the other panel. Regular landscape keeps a fixed side column for the clock and the selected panel, while portrait panels open above the board. iPad games hide the app tab bar, and the native sidebar overlays the unchanged content. On iPad and Mac Catalyst, Activity comes before Conditional moves, Analyze and Chat in the top toolbar. iPhone portrait and narrow iPad windows place it in the bottom bar, and the shared navigation container adapts it to the Duo’s vertical toolbar.

On Mac Catalyst, `SurroundUITests/testMacGamePanelsAndClocks` opens a game from Home in a 900 × 600 pt window. Chat opens by default, and Analysis opens independently. The test checks that adding the second panel widens the window to 962 pt for a 400 pt board, that the clocks switch between the title bar and a column without reducing the board, and that closing a panel or returning Home releases the minimum. The test uses a signed build and needs enough desktop space to resize the window to 1440 × 760 pt plus the title bar.

`--surround-empty-messages` clears only offline private-message threads for the empty-inbox regression. The suite selects landscape orientation itself:

```sh
simulator_id="$(.github/ci-tools/select-ios-simulator.sh 26 iPad)"
result_label="Local-$(date +%Y%m%d-%H%M%S)"
.github/ci-tools/configure-ios-simulator-hardware-keyboard.sh "$simulator_id"
.github/ci-tools/run-ipad-ui-tests.sh build "$simulator_id" "$result_label"
.github/ci-tools/run-ipad-ui-tests.sh preflight "$simulator_id" "$result_label"
.github/ci-tools/run-ipad-ui-tests.sh main "$simulator_id" "$result_label"
.github/ci-tools/run-ipad-ui-tests.sh profile "$simulator_id" "$result_label"
.github/ci-tools/run-ipad-ui-tests.sh messages "$simulator_id" "$result_label"
.github/ci-tools/run-ipad-ui-tests.sh activity "$simulator_id" "$result_label"
.github/ci-tools/run-ipad-ui-tests.sh activity-bar "$simulator_id" "$result_label"
.github/ci-tools/run-ipad-ui-tests.sh game-control "$simulator_id" "$result_label"
.github/ci-tools/run-ipad-ui-tests.sh composer "$simulator_id" "$result_label"
.github/ci-tools/run-ipad-ui-tests.sh continuity "$simulator_id" "$result_label"
```

The keyboard helper stops the Simulator.app host, shuts down only the selected simulator, updates its device-specific preference, then boots the device in a new Simulator.app process. Hardware-keyboard attachment is a best-effort optimization that can reduce software-keyboard transitions, not a test prerequisite; Simulator can keep its software keyboard visible while reporting that a hardware keyboard is attached. The helper warns when the preference or guest attachment cannot be verified, while lifecycle failures that prevent the selected simulator from returning to a booted state remain fatal. The separate XCUI preflight is authoritative and functional: the specific chat field must gain focus and accept the complete typed value regardless of which keyboard presentation Simulator chooses. It then uses the chat-background gesture to dismiss focus and verifies that the keyboard disappears. The shared UI helpers use this same single app gesture, avoiding a separate tap on the system Hide keyboard control before dismissing app focus.

On GitHub's runners the keyboard helper, and the iPhone script in each test step, switch off the booted simulator's push notification service (`apsd`) with `.github/ci-tools/stop-simulator-push-service.py`. A hosted simulator gets no device certificate from Apple, so `apsd` connects to Apple's push server and drops the connection again many times a second, and logs every attempt. Together with the simulator's and the Mac's `diagnosticd`, which handle those lines, it took 0.8 to 1.2 of the runner's three cores in six composer and continuity steps of December 21 and 22, 2026. The offline UI tests never register for push. On December 23 two hosted simulators were measured with and without the service, without Surround. While Settings was launched again and again, the three processes fell from 1.1 cores with it to 0.2 without on iPadOS 18.6, and from 0.5 to 0.3 on 26.5; the median launch fell from 4.3 seconds to 2.0, and from 3.2 to 1.7. `launchctl bootout` ends the service in the boot under way, and `launchctl disable` is stored in the simulator, so a later boot by the supervisor or by `xcodebuild` keeps it off; `simctl boot --disabledJob=com.apple.apsd` exits 0 and has no effect. The switch runs beside other work, the helper's launch of Simulator.app or `xcodebuild`'s start, because `launchctl` calls through `simctl spawn` are slow on a runner that has just booted a simulator. In a hosted run of December 24 its three calls took up to two minutes together, each with a limit of one, and in 3 of 10 UI jobs the service ran on after them. So each call may take two minutes, and the switch begins new attempts for four. Its line in the step's log says how long that took and what the last failed attempt met. The keyboard helper stops waiting for it once its step, which has ten minutes, is nine minutes old. If no attempt works, the switch warns and the tests run with the service. A simulator that has not booted within the iPhone script's five minutes keeps the service until the next test step. Outside GitHub Actions the switch does nothing, so a local simulator keeps its push service. The unit test steps, whose simulator `xcodebuild` boots, keep it too.

Two `activity-bar` journeys require a docked software keyboard. This phase temporarily detaches the simulator’s hardware keyboard by posting 13369344 to `GSEventHardwareKeyboardAttached` with `xcrun simctl spawn <UDID> notifyutil`. That clears the low byte that reports attachment. On November 24 the hosted iPadOS 18 and 26 tests both reported 1 before the phase and 13369344 after the tests, then restored 1.

The `main` parts and `game-control` use hardware shortcuts. On a hosted iPadOS 26.5 simulator, the first app registered its commands and received Command-[. XCTest detached the keyboard. Later launches had no registered commands, and the system tried to match Command-L in SpringBoard. Detaching the keyboard before the phase lost the first shortcut as well.

In GitHub Actions these phases set `TEST_RUNNER_SURROUND_UI_IPAD_SHORTCUT_KEYBOARD=1`. Before launching the app, the iPad simulator test runner checks the same notification. If its low byte is zero, the runner sets the attachment bit, leaves the other flags alone and posts the change. XCTest still sends the real keys and checks the app’s response. The script saves the initial value once per phase and restores it on exit, including on test failure. If it cannot read the initial value it leaves the keyboard alone. None of these steps writes a Simulator preference.

The runner builds once per job, then separates the main, Profile, Messages, Activity, Activity bar, game control, composer, and continuity journeys. The profile and friendship journeys live in the `ProfileUITests` class, which the `profile` phase runs and the `main` phase skips; add new profile journeys there. The entire `MessagesNavigationUITests` class runs in the `messages` phase and is excluded from `main`, including conversation-heading Profile navigation and exact draft restoration after Back. CI runs the main and Profile phases in three parts, the Messages phase in four and the continuity phase in two instead. `messages-2`, `messages-3` and `messages-4` run every fourth test declaration in their class, starting with the second, the third and the fourth. `continuity-2` runs every second declaration of `GameContinuityUITests`, starting with the second. `profile-2` and `profile-3` run every third declaration in theirs, starting with the second and the third, and `main-2` and `main-3` do the same in the `SurroundUITests` class, less the preflight and composer tests main skips. To balance the three parts, `main-2` also runs the whole `ThemedScreensUITests` class; main's other classes, `ThemePickerUITests` included, stay in part 1. Until November 2026 `main-2` ran the Malay and Indonesian localization journeys instead. They were removed because no other language had such journeys; without them part 1 would have been ten minutes longer than part 2 on iPadOS 26, so `ThemedScreensUITests` moved to `main-2`. `main_part_tests` keeps the dedicated game window and three-appearance board alignment checks in `main-2` and the own-game navigation journey in `main-3`. They count toward the rotation and run only in their assigned part. Add new tests at the end of the class to keep later tests in their current parts. Even a Mac-only declaration can otherwise move these checks into `main-1` beside the theme picker. The own-game journey took 9 to 14 minutes on hosted iPads at four cycles on November 18. With the two theme classes still in `main-3`, a slow hosted iPadOS 26 run on November 16 reached its 46-minute deadline in that part, while part 1 had finished in 26 minutes. `main-1`, `profile-1`, `messages-1` and `continuity-1` run the rest of their phase by skipping exactly what the later parts run, so a test the declaration scan misses still runs in part 1. Alternating declarations keeps the parts balanced as tests are added. `GameContinuityUITests` has its own `continuity` phase, `ActivityListUITests` and `ActivityConversationUITests` share the `activity` phase, `ActivityBarUITests` has the `activity-bar` phase, and `GameControlUITests` has the `game-control` phase; `main` skips all four. The runner sets `TEST_RUNNER_SURROUND_UI_OWN_GAME_NAVIGATION_CYCLES` to 4 unless its caller sets it, so main runs the own-game freeze regression at four cycles. Every class the runner names inherits its shared launch, element-resolution, and navigation helpers from `SurroundJourneyUITestCase`. Each test phase writes its own `.xcresult` bundle under `TestResults`. CI runs each phase whenever its job's shared build succeeds and the job is not cancelled, even when the preflight or preceding UI phase fails, preserving complete app-test diagnostics while reporting each failure directly. The runner reruns no failed test except those, at most three, that a hosted simulator crash killed or a stalled UI query failed during a supervised step (see below), and does not disable XCTest quiescence. The preflight allows five minutes per test; other UI phases allow fifteen, and up to twenty to a test that asks for more. The own-game freeze regression asks for five minutes a cycle: at four cycles a hosted iPadOS 18 runner took nearly 14 of its former 15 on November 18.

The four hosted iPad Messages parts set `TEST_RUNNER_SURROUND_UI_FULL_SIZE_IPAD=1`. The compact-only journeys use `launchCompactMessages` to skip before launching Surround on those full-size iPads. They keep their places in the four parts and appear as skipped in the results. Elsewhere the helper launches Messages and checks the actual layout. Use `launchMessages` for adaptive, wide and window-resizing journeys so they still run on CI. To exercise the early skips locally, set the same variable when running a Messages part on a full-size iPad.

The iPad mini rotation journey needs two columns in a portrait window narrower than 800 points. With the same flag set, it uses the simulator’s display dimensions and scale to skip before launch if the shorter side is at least 800 points. On smaller iPads, when the display information is unavailable, or with the flag off, it launches in portrait and checks the window width and column layout.

In CI, each iPadOS version runs the UI suite in four parallel jobs: main, profile, messages, and composer/continuity. Main and Profile run as three steps and Messages as four, each part with an independent 50-minute limit and its own result bundle. After its four parts, each Messages job runs the `activity` phase as a 30-minute step and then the `activity-bar` phase as a 45-minute one, and after its three, each profile job runs the `game-control` phase as a 45-minute step. `ActivityBarUITests` takes about ten and a half minutes on a local iPadOS 26 simulator, the sidebar journey 283 seconds of it, and five on iPadOS 18, which skips that journey. At a hosted runner's usual twice that, the iPadOS 26 class would need about 22.6 of the Activity step's 26 minutes, leaving no room for the supervisor's one rerun of the sidebar journey, about nine and a half minutes there; 45 minutes, interrupted at 41, hold the class and that rerun even at 2.3 times the local pace. On November 24 the Activity bar step took 20.7 minutes on a hosted iPadOS 26 runner and 11.0 on iPadOS 18, about 1.9 times the local pace, and the two Messages jobs took 153 and 123 of their 310 minutes. The independent `ipad-messages-ui-tests` and `minimum-ios-18-messages-ui-tests` jobs each have a 310-minute outer limit, five minutes above the sum of their step limits, build their own products, and retain results in `surround-ipad-messages-ui-test-results` and `surround-ios-18-messages-ui-test-results`. Composer gets a 50-minute step limit, like a part, and continuity two 45-minute steps of its own, one for each of its parts; adding continuity tests does not consume the composer's budget. The composer/continuity job runs its ten-minute keyboard preflight first and has a 175-minute outer limit, leaving 25 minutes beyond the combined UI step limits for setup, build, and upload. In seven hosted iPadOS 26 runs of November 15–19 the preflight step took 2.6 to 5.3 minutes, its test up to 163 seconds of its former three, and twice the test passed but `xcodebuild` was still finishing when the step's former five minutes ran out. Both main jobs have 185-minute outer limits, and the iPadOS 26 profile job 230. The `minimum-ios-18` job pairs the iOS 18 unit tests with the profile and game control UI tests, reuses the UI derived-data directory for that sequential unit step, and has a 250-minute outer limit. Its UI steps run whether or not the unit tests pass. While a failing unit test still skipped them, one test that failed in every run from November 21 kept the iPadOS 18 profile and game control tests from running for a week. The game control phase takes about nine minutes on a local iPad simulator; on November 18 it took 16 minutes on a hosted iPadOS 26 runner and 13 on iPadOS 18, and the profile jobs, at 1 hour 45 minutes and 1 hour 19, still took less time than the main jobs, at 2 hours 11 minutes and 1 hour 58. Each job builds its own test products. Matrix fail-fast is disabled so a failure on one OS cannot cancel the other OS's composer/continuity coverage.

Each part step, and the Activity, Activity bar, game control, composer and continuity steps, run `xcodebuild` under `.github/ci-tools/supervise-ipad-ui-test-part.py`. So do the iPhone lanes' three test steps, through `run-iphone-ui-tests.sh`, with the limits given under the iPhone tests above. At 46 minutes the supervisor interrupts `xcodebuild`'s process group, as Ctrl-C would, so `xcodebuild` can still finish its result bundle inside the 50-minute step. The 50-minute composer step is interrupted at 46 minutes, as the main, Profile and Messages parts are, the 45-minute game control and Activity bar steps and continuity's two parts at 41, and the 30-minute Activity step at 26. In four hosted iPadOS 26 runs of November 18–19 the composer step took 32 to 41 minutes, and in one a stalled query left 140 seconds of its former 41, too few to rerun the 300-second test. Those five phases run under the supervisor wherever they run, so a local run also stops at its deadline and can rerun a test; a recovered run says so in its output and keeps the first attempt in `TestResults/<bundle>-Diagnostics`. Interrupting `xcodebuild` alone is not enough: it waits on its app-launch workers and never writes the bundle. A group still running 90 seconds later receives SIGTERM, then SIGKILL 15 seconds after that. A step stopped this way fails with status 124, and the interrupted test is recorded as "Testing was canceled". The deadline counts from the start of the step. In thirteen runs of October 26–28, main's former two parts reached it on both iPadOS versions, which is why main now runs in three (see below). Profile and Messages parts took up to 44 minutes, apart from steps in which a test exceeded its 15-minute allowance; in 7296e1b's run, iPadOS 26 `profile-2` reached the deadline without one, so Profile now runs in three parts too. In November, Messages' two parts reached it with no test failing: iPadOS 26 `messages-1` on November 17, while `xcodebuild` was finishing, and in three attempts of one run on November 19, the last with `messages-2` too, and iPadOS 18 `messages-1` on November 17. On November 16 an iPadOS 26 `messages-1` that had failed a test kept 26 seconds, too few to rerun it. Replayed over eleven Messages jobs of November 16–19, three parts would have put three of the four slowest journeys, all at wide layouts, in part 3, at up to 41 of its 46 minutes, so Messages runs in four: each part's tests take 12–30 minutes at the median and at most 32. A cancelled workflow signals only the step's shell, so the runner's process cleanup, not the supervisor, ends `xcodebuild` then.

Every supervised step writes `TestResults/<bundle>-Diagnostics/`, whether it passes or fails, and the workflow uploads it with the result bundle. It keeps:

- the step's console;
- `status.json`, with each test's start, duration and outcome as the console gave them, the step's exit status, the VM's uptime and, after a failure, the rerun decision;
- the host's `top` (its 12 busiest processes) and `vm_stat`, every five seconds from the step's start, in `host-top.txt` and `host-vm_stat.txt`; `status.json` sums them up for the whole step and for each failed test (`host`): idle processor time, load, free memory, pageouts and swaps, and the busiest processes. `vm_stat` prints its header again every 21 rows, and the row after each header counts since the Mac started: on December 6, 2026 the totals that counted those rows as intervals were too high in every step, most ten times or more. Such a row also ends an interval, about one in 21, whose counts are the row's own less those of the last such row and of the rows between; when that cannot be told (a count shortened to K, M or G, a line among the rows that could not be read or was of another width, or counts that went back), the interval is left out and counted (`intervalsLeftOut`). A `top` row that claims more processor time than the host has, as a short-lived process's 770 million percent did, is left out too and counted (`rowsOverHostCPU`), and processes of one name are added up in each sample, for their mean and their maximum alike;
- the stacks sampled while an XCTest activity stalled, under `stacks/` (see below);
- in the iPhone game control steps, the live stream of `backboardd`'s dropped touch events, in `dropped-events-stream.ndjson` (see below).

When the first attempt fails, the folder also keeps:

- the crash reports written during it (each is described in `status.json`; reports beyond 32 MB in total are listed without being copied);
- the `CoreSimulator.log` lines written during it: every rendering-service recovery line, up to 1 MB of other rendering-service and device-state lines, and the last 4 MB of the rest, without the repeated device-identity errors that make up nearly all of CI's log (`status.json` counts what it leaves out);
- the simulator list;
- the lines of the simulator's own log that name a touch it cancelled, a touchscreen that attached or disappeared, a contact going down or lifting, or a touch event that `backboardd` dropped, in `simulator-touch-log.ndjson`, read only when a failure's text names no other cause for a rerun (`status.json` lists the cancelled touches and the dropped events by test and says how far back the log went, or says why it was not read);
- a screenshot taken at the deadline.

**Launch assertion timeouts on iPadOS 18**

On the first few launches of a step, XCTest can time out waiting for a background assertion even after Surround reaches the foreground. In three hosted jobs, `testmanagerd` received the requests but only reported the targets missing after XCTest had terminated them. The next launch acquired its assertion and passed.

The supervisor can rerun up to eight affected tests once in `<bundle>-Rerun.xcresult`. Every failure must be the exact background assertion timeout with a distinct positive PID. The result bundle and console must agree on the tests and PIDs. They must be the first consecutive launches in a complete run, before automation setup. Tests that skip without launching do not break the sequence. An app or runner crash, interrupted run, or mixed failure rules out this recovery.

Only for a qualifying failure on a booted iPadOS 18 simulator with time to retry, the supervisor reads `testmanagerd` messages into `simulator-launch-log.ndjson`. For every PID, the daemon must see the request, observe termination at least 10 seconds later, then report the missing target. A successful reply for the next passing Surround launch must follow the delayed errors. The console supplies its PID at teardown. An incomplete read or missing evidence leaves the step red. The first attempt's `launchAssertions` in `status.json` records the decision.

Launch failures cut tests short. The supervisor reserves 100 seconds per test plus 100 seconds for `xcodebuild`, with the usual five-minute minimum. The log read can use up to 60 seconds of spare time. The original deadline still applies. Only the failed selectors run again, and the rerun bundle must show a pass for each test with each selector named as passing in the console. The job summary labels the incident “launch assertion timeout” even after recovery.

**Other UI test reruns**

A rerun that leaves the step red adds its own console, crash reports and `CoreSimulator.log` lines under a `rerun-` prefix. A step that fails also keeps the simulator's log as the step's end read it, in `simulator-step-log.ndjson`, SpringBoard's lines beside a long silence, in `springboard-log-<n>.ndjson`, each failed test's touches when the read of the step's log was cut short, in `touch-log-<n>.ndjson`, and XCTest's idle requests over its longest idle waits, in `xctest-idle-log-<n>.ndjson` (see below).

The supervisor can rerun failed tests once into `<bundle>-Rerun.xcresult`. All of the following conditions must hold.

- every failure is a signal crash ("Test crashed with signal term" or kill), a supported query timeout, a lost connection under a query, a failure during a test in which the simulator cancelled a touch, or the single late popover release described below. A query timeout begins with "Failed to resolve query", "Failed to get matching snapshot" or "Failed to get matching snapshots" followed by "Timed out while evaluating UI query." The same three beginnings followed by "Lost connection to the application (pid N)." identify a lost connection. A timeout inside a tap needs the additional evidence below.
- for a crash, a `SimRenderServer` crash report or CoreSimulator's SimRenderingServices recovery appeared during the run;
- for a cancelled touch, the simulator's own log shows it between that test's start and its end: `backboardd` called the touch's virtual touchscreen an unknown digitizer, and that same touchscreen then disappeared with the contact still touching. The supervisor asks the log with `xcrun simctl spawn <simulator> log show`, from two seconds before the earliest such test started, and places a touch by the start XCTest prints for each test ("Start Test at") and the time the test ran. `simctl spawn` needs a booted simulator. After a simulator crash `xcodebuild` boots the simulator again by itself and shuts it down as it ends, so the supervisor then boots it first, as it does before a rerun, when a rerun could still follow; the log keeps what it wrote before the shutdown. A log that does not answer within 60 seconds, or cannot be read, gives no touch, and the reason for no rerun then says that the log was not read;
- no Surround or test-runner crash report did, with one exception: a report of Surround whose exception XCTest's own code raised under a failed UI query (see below). Such a report must name the process that a lost connection named, or have been captured while a test that failed on a UI query ran, or within 30 seconds of its end. A lost connection needs such a report for its process;
- no test exceeded its execution time allowance;
- no more than three tests failed;
- for a query timeout, a lost connection or a late popover release, the app's last idle wait before the failure did not end with XCTest noting that the app never went idle ("App animations complete notification not received" or "App event loop idle notification not received"). In CI, the one query timeout that matched a hang, a continuity test whose same step failed elsewhere with "process main thread busy", came right after such a note; none of ten stall timeouts did. The note also appears in tests that recover, so a later idle wait of the app clears it. The composer phase's keyboard-animation stall prints it too, so a composer timeout right after that stall stays red;
- enough time remains before the deadline, both when the supervisor decides and again once the simulator is ready. A crash, or a test whose duration the console did not report, needs at least five minutes. Query timeouts, lost connections, cancelled touches and late popover releases need about 100 seconds of `xcodebuild` overhead plus the time the failed tests ran in the first attempt, until they failed, so a short test can still be rerun near the end of a step. A rerun that overruns is stopped at the deadline, and the step fails as it would have without one.

XCTest also reports a query timeout as `Failed to tap "identifier" Button: Timed out while evaluating UI query.` or the same message for a Switch. The tap looks up its target again during event synthesis. To qualify for a query rerun, the timeout must precede synthesis. The supervisor checks the failed test’s last five XCTest activities before its console error. They must be a tap on that control, a wait for Surround to idle, a Find of that control and the same Find with `(retry 1)` and `(retry 2)`. A different activity, including `Synthesize event`, breaks the sequence. The test name and full failure must agree with the result bundle. When a tap timeout is present, `attempts[0].tapQueryTimeouts` in `status.json` records the matching console evidence. The usual query guards still apply and the rerun must pass. A separately confirmed cancelled touch keeps its own rule.

On hosted runners XCTest's own code sometimes ends the app under a query. XCTest's library inside the app, `XCTAutomationSupport`, evaluates each query on the app's main thread. When one evaluation outlasts 60 seconds the library gives up, but its block on the main thread goes on, asks a snapshot that no longer has a data source for one more attribute, and raises an exception that nothing catches ("Illegal fault request … snapshot has no data source"). The app aborts, and the test fails with "Lost connection to the application (pid N)", or with the query timeout when XCTest's own timeout came first. The app's crash report gives an abort (`EXC_CRASH`, `SIGABRT`) and no reason. Its last exception backtrace tells whose fault it was. It starts with that assertion, frame by frame: the throw (`__exceptionPreprocess`, then `objc_exception_throw`), Foundation's assertion handler, and `-[XCElementSnapshot _fetchSimpleValueForKey:]` in `XCTAutomationSupport`, the fetch of a snapshot's attribute. The report names the handler's frame `_userInfoForFileAndLine`, at offset 0: that is the function after the handler in Foundation, and the throw is the handler's last instruction. None of the app's own code lies above `XCTAutomationSupport`'s last frame, the block on the main run loop. The supervisor reads exactly that from the report (`raisedByXCTest` in `status.json`, beside the report's `pid` and `capturedAt`). Any other report of the app still forbids a rerun: an exception that the app's own code raised when XCTest called it; one that a system framework raised under XCTest's query, such as Foundation's for a key that a snapshot does not have, which starts with Foundation's own frames where the handler's would be; any other exception of XCTest's own; and a report without a backtrace or without symbols. XCTest has a twin of this assertion in `-[XCElementSnapshot _fetchPrivilegedValueForKey:]`, which only a snapshot's label uses (Xcode 27.2). No report has shown it there, so it is not rerun. In the hosted runs of November 13–30 this happened twice, in different tests: on iPadOS 26.5 on November 27 and on iPadOS 18.6 on November 30. In the second, the app's main thread ran nothing but XCTest's search for 65 seconds, where a search like it had taken under two seconds just before, and the whole simulator ran at about 8% of its usual pace for exactly that time. What slowed it is not known. To check such a failure afterwards, read `lastExceptionBacktrace` in the report under the step's `DiagnosticReports`, with each frame's image from `usedImages`. A local simulator never takes 60 seconds over a query by itself, but `lldb` attached to the app during a UI test can provoke the fault: stop at `-[XCElementSnapshot _fetchSimpleValueForKey:]` a few fetches into a query's block (`__XCTPerformOnMainRunLoop_block_invoke`, under `XCTElementQuery`), hold the app there for 61 seconds, let every other thread run for a moment, and let the held thread go on. On December 1 this ended the app on an iOS 18.6 simulator under Xcode 27.2 with the hosted runners' console lines, failure text and crash report, and the supervisor's rerun of the test passed. Held at the first fetch of a block, the app survived: XCTest timed the block out and replied, and the block had no fetch left to make.

On hosted runners, accessibility queries sometimes stall in episodes late in a job, and the stall fails whichever test is running. Before a rerun, the supervisor polls `simctl` until the simulator reads Booted, boots it if `xcodebuild` left it Shutdown after a crash, and then waits for `simctl bootstatus` to report that the boot finished. Reading Booted is not enough: after a crash, SpringBoard once refused to launch the test runner ("Busy", "Application failed preflight checks") for a rerun started at Booted. The wait is limited to three minutes and to the time the rerun can spare. A listing or command can run a little past that limit; the supervisor then checks the time again and does not rerun. `boot.log` in the diagnostics folder records the simulator's states and `simctl`'s output during the wait. The same wait comes earlier, before the simulator's log is read, in a step that needs the log and whose simulator is shut down.

On hosted runners the simulator also sometimes cancels a touch that XCTest synthesized. XCTest plays each tap, press or drag through a virtual touchscreen that it attaches for that one event, and `backboardd` now and then receives the first touch before it has registered the touchscreen. It logs `*** unknown digitizer`, drops the events after the touch-down, and cancels the contact when the touchscreen detaches (`cancel -- digitizer did disappear`, its state still listing the contact as touching). The app gets a touch that began and was cancelled: a button dims and its action never runs, XCTest still reports the event confirmed, and whatever the test waits for next never comes. In the hosted runs of November 14–28 this was 16 of the 40 failed UI tests whose steps' system logs were read, in fifteen different tests, on iPadOS 18.6, on iPadOS 26.5 and on an iOS 26.5 iPhone. The two lines came 0.16 to 0.19 seconds apart, and each of the sixteen touches fell inside a test that failed. None of the query timeouts, service errors, outage-window failures and other assertions among the 40 had it. Neither line alone is the fault: twice an unknown digitizer's touch was lifted and its test passed, and a system gesture that takes a touch over cancels it too, with the touchscreen still attached (`canceling paths contacts … -- Soft`). A failed step's result bundle keeps the simulator's system log, so a failure can be checked afterwards: `xcrun xcresulttool export diagnostics`, then `log show --archive` on the `system.logarchive` inside, with the predicate the supervisor uses (`TOUCH_LOG_PREDICATE`). Until November 30 the iPhone navigation job ran `xcodebuild` without the supervisor, so a touch cancelled there failed its step. One of the sixteen was there, and on November 30 two more, in two runs of `main` in a row: each time the compact account journey failed after a tap that did nothing, Done in Settings and then Back from the Profile, and each step's log has one such touch at that tap. The job's steps now run under the supervisor.

Only the failed tests, at most three, run again under the same deadline. The step turns green only when the rerun bundle shows that they ran and passed, with one exception: a test that a simulator crash alone failed may skip itself, if the rerun's console names it as skipped.

The exception is for tests of another device or layout. They skip in an ordinary run too, and that run is green. Many find out only once the app is up, so a simulator that crashes during the launch fails such a test before it can skip, and its rerun can only skip. While a skip did not count, three steps stayed red for it in the hosted runs of November 30 to December 19, each with one of Messages' compact journeys on an iPad. For all other causes the rerun must pass. A skip leaves the original failure unresolved.

The supervisor does not judge why a test skipped, and an ordinary run does not either. So a test must not skip where the app may be at fault: on an iPad, Messages' wide journeys fail when their second column, or a search field that takes a tap, does not appear within 30 seconds. Five journeys still skip on the very iPad they are for, because of the simulator's state, and after a crash that counts too: Messages', New game's, Home's Appearance's and the game bar's returns from the background on iPadOS 18, when RunningBoard stalls (`returnThroughHomeScreen(_:probe:step:after:)`), and Game Detail in a resized window, when no docked keyboard appears. On an iPhone with iOS 18 Messages' return, New game's, Home's Appearance's and the second sheet's over Settings would skip for the same stall, which no run has shown there.

The step's warning annotation names the SimRenderServer exception when a crash report was written, CoreSimulator's recovery otherwise, the query timeout, XCTest's own code ending the app, the cancelled touch or the late popover release. The annotation includes the reason for a skip. The first bundle still records the failure. Other assertion failures, including those that follow a crash in a slowed simulator, test timeouts, an app main thread that XCTest reports busy ("process main thread busy"), a query timeout right after the app never went idle, and a crash of the app that XCTest's own code did not cause are never rerun. An app hang that only makes a query time out, without such a note, cannot be told from a stall, so the warning annotation is worth reading. After changing the supervisor, run `python3 .github/ci-tools/tests/test_supervise_ipad_ui_test_part.py`, which uses fake tools only.

Another touch fault fails a test without cancelling a touch, and is not rerun. Twice, on December 4 and 5, 2026, the iPhone game control step failed on iOS 26.5 because a tap on the in-game control's popover dimming region did not close the popover. Each time the tap came right after a touch and hold that dragged upward from 52 points above the screen's bottom edge. At the drag's first move SpringBoard's main thread went silent for 2.5 and 3.7 seconds, `backboardd` dropped 49 touch events up to the lift (`#BKSendHIDEvent: … -- Digitizer event dropped`, category Common), and when the touchscreen disappeared it kept the app as a latent system-gesture destination (`latentSystemGestureDestinations: (<BKTouchDestination: …>)`). The next tap met that open gesture: UIKit held it back from the popover, and the board took it later. None of 712 touches in ten iPad steps' logs, nor any of the 81 passing touches in each failed step, dropped an event. Of the 2,494 touches that the step's log read (below) found in the hosted run of December 6, one did: 12 events in a slow drag of a passing test, with no latent destination. A latent destination alone is not the fault: it also ended passing touches that SpringBoard handled late, a job's first touch held by `backboardd`, and two passing taps on December 6. Nor are iohid's "Event enqueue" lines, which come with passing touches. So the touch log keeps every disappearance, `backboardd`'s drop lines, and each touchscreen's attach and its contact's lines (`contact 2 presence: touching`, then `none`), which cut the log into touches: a touch runs from its touchscreen's attach to the first cancel that names its sender, and a drop belongs to the touch then under way. After an unknown digitizer `backboardd` cancels two states of one sender, in either order, so a touch takes a contact still touching and latent destinations from each of its cancels: in 7 of 14 cancelled-touch faults in 25 CI steps' logs the cancel without the contact came first. In both failures all 49 drops and the latent destination came in the drag-off's touch, and the touch after it kept a latent destination too. When one touch of a failed test both dropped events and kept a latent destination, `status.json` says so (`popoverFault`, under `cancelledTouches` › `droppedEvents`, which lists each touch that did either) and a warning annotation names the fault. Six passing drag-offs read on December 6, four on iPhones and two on iPads, had neither, too few to show that drops never come in one, so the fault is not rerun; every step now counts its touches with drops at its end (see below), passing ones too. Every synthesized event ends with a disappearance, so the first kept line (`firstLineUTC`, beside the query's `queryStartUTC`) shows that the simulator's log reached back at least that far: it is the first touch after the query's start, which can come a minute or more after it. The step's log read (below) shows better how far back the log reached, by its first minute tick. The iPhone lanes' game control steps also watch `backboardd`'s category Common live (`--watch-dropped-events`), which in the failed steps held nothing but the drop lines, and sample SpringBoard and the app at the first drop of each burst: the stall still had 1.9 to 3.2 seconds to run after it. The watch runs `log stream` for 60 seconds at a time, since a stream inside the simulator can outlive the `simctl` that started it, and stops after five streams that fail. It is blind between streams, for at least 43 of 404 seconds and 148 of 989 in the two watched steps of December 6, so `status.json` gives each stream's start, first line and end (`streamTimes`). The watch stops before the step's log is read.

A plain outside tap can leave Activity open after a link over a theme demo (iOS 26 iPhone runs 455, 493 and 514) or a game menu (506). Surround's window got the release before XCTest disconnected the virtual touchscreen. SpringBoard dispatched it afterwards, with Surround still pending as a system gesture destination. Delaying SpringBoard on a simulator reproduced the failure. The board handled the input and SwiftUI never called the popover's dismissal binding.

Only the hosted iOS 26 iPhone game control step enables `--rerun-late-popover-release`. It can rerun one of the three `DemoGameUITests/testGameTakesTouchesAfterLinkOver…` journeys or `GameControlUITests/testALinkClosesWhateverCoversTheWindow`. The only failure in the result bundle and console must be “A tap outside closes the popover”. The last tap must target `PopoverDismissRegion` and lead directly to the popover checks.

Before deciding, the supervisor reserves the time needed to rerun that test and reads the simulator log from event synthesis through the last check. It requires one complete tap with the dispatch order above, a lift, matching window identifiers and no dropped events or app gesture state change. Missing or extra events disqualify the tap. A pending gesture alone also occurs on successful actions. The earlier drag fault described above remains diagnostic only.

The supervisor checks the remaining time again and reruns the whole test once. Both the rerun bundle and a console pass for that same test are required for recovery. Look for the “Late popover release” warning, `rerun.causes` containing `lateRelease` and `stepLog.demoDismissals` in `status.json`. The first trace (`demo-dismissal-<n>.ndjson`) stays with the original failure even on recovery. A failed rerun can add a separate trace. Reads made after the final decision, including those on other lanes, only provide diagnostics.

The supervised iPad steps enable `--watch-own-game-queries` for `testOwnGameNavigationAndSwitchingRemainResponsive`. The supervisor watches every `Checking existence of` and `Find the` activity throughout the test, including later polls and queries before the first checkpoint. An XCTest retry marked `(retry N)` for the exact same operation and element keeps the original timer and any pending request alive. It cannot start another capture. A new poll, a different operation or element, a test error or a checkpoint ends that watch. After 10 seconds without progress on a query, it requests one two-second sample of Surround. It checks again after looking up the process ID and skips the sample if the query, phase, test or attempt has ended. This leaves test timeouts, assertions and rerun decisions unchanged. The iPhone runner leaves the option off.

The first watched query starts a background lookup on the Mac. The supervisor uses `ps` to find a single Surround executable installed under the selected simulator’s device ID. When a query stalls, it checks that the process ID, start time and full executable path still match. Each `ps` call has a two-second limit. If the first lookup is unfinished, ambiguous or cannot be verified, the supervisor falls back to that simulator’s `launchctl list` while the query is still active. Launch, termination and a new test attempt clear the cached lookup. The host process list stays out of the artifacts.

The supervisor reserves up to three query slots per step across the initial attempt and any rerun. At most two can be for elements other than Game Detail (`game.detail.26268398`) and the second game’s button (`game.activeGames.entry.26268399`). If the query ends during discovery or no app process is found, the supervisor returns the slot and keeps the diagnostic record, so a step can have more than three records. A sample that starts still counts even if it produces no call graph. The same probe and worker availability checks apply as for idle waits.

Look in `status.json` under `stacks.captures` for `kind` equal to `ownGameQuery`. The `activity` names the query. When available, `checkpoint` gives the latest cycle, phase, orientation and control state. The time from requesting a capture to starting process discovery is `discoveryDelaySeconds`. Under `queryProcess`, check `prefetch` for the early lookup outcome and `verification` for the PID recheck. Completed lookups include `prefetchSeconds` and `verificationSeconds` even on failure. A pending early lookup never blocks verification or fallback. The `source` field records `ps` for a verified match, `launchctl` for a fallback attempt or `null` if the query ended before fallback. A query that ended during discovery has `activityEndedBeforeRound` equal to 1 and no sample. Check `rounds[0].sample.callGraph` for a usable stack in `app-1.txt` under `directory`.

The incident table shows “own-game query stack captured” when the diagnostics include a call graph for a test that failed on its first attempt. The sample can come from either attempt. Compare the capture time and checkpoint with the console to identify the query it sampled.

Only the hosted iOS 26 iPhone navigation step enables `--watch-springboard-focus`. If setting orientation or checking for interrupting elements takes 30 seconds, the supervisor asks for one second of SpringBoard stacks. Device and interface orientation notifications can arrive during the same request, so they keep the original timer. A slow check can succeed. In run 523 one took 53 seconds before another timed out. These captures never trigger a rerun.

Look for `springBoardFocus` in `status.json` under `stacks.captures`. The supervisor verifies the SpringBoard PID, start time and executable from the step's simulator probe, falling back to the simulator's current job list. It checks that the activity is still pending before sampling. The step can take two samples, including any rerun. An empty lookup uses no slot. Each sample shares the ordinary capture worker and reads symbols at normal priority for up to 150 seconds. If `rounds[0].samples.SpringBoard.callGraph` is true, compare `SpringBoard-1.txt` in the capture directory with the simulator log in the result bundle. Check that `testmanagerd` was fetching `XC_kAXXCAttributeFocusedApplications` from that SpringBoard PID at the time. The console alone cannot identify the active accessibility request.

The supervisor also samples stacks while XCTest waits, and decides nothing by them. XCTest prints each activity as it begins (`t = 19.97s Wait for com.honganhkhoa.Surround to idle`), so a console that stays silent after one means the activity is still running. When the app's idle wait has run 20 seconds, the supervisor samples the app three times, for two seconds each and three seconds apart, with its processor time from `ps`, and stops once the wait ends, which it checks before the first round too: on December 6 both iOS 26.5 idle-wait captures that sampled began 3.3 to 4.2 seconds after their wait had ended. When a synthesized event (`Synthesize event`) has waited four seconds for its confirmation, it samples `backboardd`, SpringBoard and `testmanagerd`, which hands XCTest's events on to `backboardd`, together, at 4, 9 and 14 seconds, whether or not XCTest has moved on: XCTest confirms an event itself after five seconds, while `backboardd` held a job's first touch 11 to 16 seconds, SpringBoard confirmed it only 35 to 48 seconds after it began, and in one of those failures `testmanagerd` logged the event 7.3 seconds after XCTest began it. Each round starts on its own time and never waits for the one before it. The simulator's `launchctl list` gives their process identifiers, which are the host's, and the host's `sample` reads them. The list took 2.0 to 15.1 seconds on hosted runners, 5.7 at the median, and may take 15; one cut at that limit had printed every job, so what a list printed is read whether or not it finished, and a capture that finds no process says whether its list was cut. The rounds count from the first, which starts once that list is read, so a slow list moves them all later and never starts them together. `sample` stops the process at each of its samples, 10 milliseconds apart, so it samples at normal priority: at background priority one held a process up to half a second at a time on a loaded Mac, against 24 milliseconds at normal priority. It then reads the symbols for the stacks it took, and writes nothing until it has: the first sample of a simulator's process on a Mac read that runtime's symbols for 73 seconds, against 1 to 3 for every later one. So once it says it has sampled, it is moved to background priority (`taskpolicy -b -p`): `backgroundAfterSeconds` says when, which is when its stacks were done, and a sample that never says so keeps its priority. A sample may take 150 seconds, and one cut at that limit or at the step's end keeps no stacks. One still running after its SIGKILL, as one on a loaded iOS 26.5 runner was, keeps its process identifier and is killed again at the step's end (`stillRunningAfterKill`, `stillRunningAtEnd`). `callGraph` is true only when its call graph names a thread. `-mayDie` is left out, since with it `sample` reads every symbol before its first stack. One capture runs at a time, on a thread of its own, and a step takes at most three for idle waits, six for events and three for dropped events; `status.json` lists each capture with its directory and counts the requests passed over (`stacks`). A capture still running when the step ends gets 15 more seconds, and none after the deadline or a signal; a signal during those seconds ends them, and `status.json` is still written. The first supervised step of each CI job samples `backboardd` once, for a second, as the step starts, normally before the first test touches the screen, on a thread of its own, and records the outcome and how long it took (`stackProbe`). On December 6 every iOS 18.6 probe kept its stacks, after 5 to 247 seconds, but on iPadOS 26.5 three of four probes were cut at five minutes and the fourth took 285 seconds, the iOS 26.5 iPhone probe's job list was cut at 15 seconds with nothing printed, and both iOS 26.5 captures that sampled were cut at 150 seconds with no stacks. Those probes read their symbols at background priority, which also throttles reading the disk. So the probe now keeps its normal priority (`saidAfterSeconds` says when it had sampled) for up to 15 minutes, beside the tests, and one whole cold read shows whether that was the cause; once it has a call graph it samples `backboardd` once more, as a capture would (`later`), to show whether a later read is fast: right away, so usually during the tests, otherwise during the step's end reads, and it is stopped if it still runs 15 seconds after them. Until a probe of the job has a call graph, the job skips idle waits and own-game queries (`skippedUntilProbeCallGraph` counts both). The other captures do not wait. The probe's `outcome` is `callGraph`, `timedOut`, `noCallGraph`, `noProcess`, `stopped` or `error`, and its job list may take 45 seconds, so its sample may start after the first touch. The job's later steps copy the record, and probe again when the probe before found no `backboardd`, was stopped with its step, failed, or left no outcome, but a job probes at most twice (`attempt`), so that a job of short steps does not repeat the read beside each step's tests. A probe cut at its own limit is not repeated, and a job whose probes wrote no call graph skips idle waits and own-game queries throughout.

Once a step's outcome is final, the supervisor reads the simulator's log once more, and decides nothing by it (`stepLog` in `status.json`). It gives the app's pace, SpringBoard's minute ticks, every touch of the step and the corrections of XCTest's animation count (`animationCount`, see `XCTestAnimationCount` below), passing steps included, so that a failure's numbers have a baseline. UIKit logs each update sequence that it counts as a stall (`UpdateCycle.Stalls`), and Core Animation each such commit (`Transaction.Stalls`), as a signpost whose message holds the stall's start in mach ticks. In twelve CI steps read in December 2026 both lasted the whole step in the simulator's log, on iOS 26.5 and 18.6 alike. For each test, a rerun's too, `pace` gives the number, median, 90th percentile and longest of the update sequences, of the commits, and of each launch's first commit, apart: most commit stalls lie inside an update-sequence stall, and in those twelve steps a launch's first commit was the longest commit of each of 103 launches, 2.2 to 10.4 seconds on iOS 26.5 and 1.2 to 5.3 on 18.6. In the 28 steps of December 6 whose log was read whole (all ten cut reads were iPadOS 18.6), launch commits took 1.6 to 13.2 seconds on iOS 26.5 (18.0 in a skipped test) and 0.5 to 4.9 on 18.6, and in 4 of their 347 passing tests an ordinary commit outlasted the launch's. It also gives the time from the test's last stall to its end, at most 15.4 seconds in tests whose signposts were intact before December 6 and 35.0 in those 347 tests, 92 in a passing test inside a 232-second loss of every process's signposts, and 154 in the Zen test's hang of December 5, and counts RenderBox's errors, whose bursts of "no surface" came in passing tests too. A test with no stall at all lost its signposts or had no app running. A passing test had a 51-second update, and a test's 90th percentile varied up to threefold between passing runs, so compare a test with its own passing runs, or the step as a whole. SpringBoard's status-bar timer logs `Handle mach timer callback` about 33 milliseconds before each minute on iOS 26, and runs late when SpringBoard is busy across a minute: 21.5 and 24.2 seconds in the preflight's failures of December 5, 2026, and up to 10.5 in passing Composer steps. iOS 18.6 logs no such line; its `time is unchanged, still enabled`, which came within 0.05 seconds of each minute, stands in. `springBoardMinuteTicks` lists each tick more than a second late with the test it fell in. A tick's lateness is its time past the minute before it, and one in a minute's last second is early. The timer is set again for the next minute when it fires, so a tick that comes 60 + L seconds after its minute reads as L seconds late and also leaves a minute that no tick stood for; `missedMinutes` lists each such run with the test running at its first minute, beside the longest time between two ticks (`longestGapSeconds`). A SpringBoard that is down across a minute leaves a missed minute too, as in a Continuity step on December 1, 2026, while in the next step SpringBoard restarted within a minute and left neither a missed minute nor a late tick. The supervisor reads the ticks without the process that logged them, so it cannot tell a restart from a held tick, nor see a restart that left no missed minute (a failed step's kept log shows both, by `processID`), and it reads the restarted SpringBoard's first tick like any other: 1.04 seconds late in the first of those steps. A stall that crosses no minute leaves no late tick, as neither popover drag-off did. `touches` counts the step's touches, those that went down, dropped events or kept a latent destination, and those that did both, and lists each that did either, or was cancelled with its contact still touching, with its test. When the step failed, the supervisor then reads SpringBoard's own lines for each failed test in which a touch went down, at most five tests and the last ten minutes of each, and gives SpringBoard's longest silence inside each touch, on any thread (`springBoardSilences`): 1.40 seconds in each popover failure's drag-off and 5.4 to 11.6 in the preflights' held touches, against at most 0.49 in 334 passing touches of three Composer steps and 1.04 in a passing window-resize drag, so it labels nothing. Typing touches, whose contact never goes down, reached 0.9 seconds and are left out. When the read of the step's log was cut at its limit, the supervisor first reads each failed test's touches from that test's own window (`touchQuery`, into the file that `touchLog` names). For the five longest idle waits of the step that stayed quiet for 20 seconds, the supervisor also reads XCTest's own lines in the app over the wait (`idleWaits`). It counts XCTest's requests for the app to say when its animations and its main run loop are idle, the app's replies, and the stops of animations that XCTest never saw start (none while `XCTestAnimationCount` corrects the count), and gives the first request about animations that got no reply. In a hosted continuity hang of November 28, 2026, XCTest asked about once a minute whether the app's animations were idle and got no answer, while the app answered all 14 run-loop requests, nine within a tenth of a second and the slowest after 4.3 seconds. The queries run only on a booted simulator, from the step's start. Each may take 0.15 seconds for each second of log it asks for, and at least 45: on December 6 a read of the whole step took 9.1 to 45 seconds, 0.037 to 0.101 seconds for each second of an iOS 18.6 step and 0.0085 to 0.021 for an iOS 26.5 one in 18 of 19 reads (0.11 in an iPhone job's first step, on a saturated host), and the 45 seconds then allowed cut 10 of the 16 iPadOS 18.6 reads short. A read of the step's log cut at its limit records how much it wrote and the time of its last whole entry (`lastEntryUTC`, `readThroughSeconds`). A signal stops the queries, and they end by two minutes past the deadline. Their lines are kept only when the step failed (`simulator-step-log.ndjson`, `touch-log-<n>.ndjson`, `xctest-idle-log-<n>.ndjson`), and SpringBoard's only beside a silence of a second or more (`springboard-log-<n>.ndjson`).

XCTest can also wait although nothing moves. Before and after each action it waits until no UIView animation runs, and after a minute it goes on with "App animations complete notification not received, will attempt to continue." It counts these animations inside the app: up when UIKit hears that one has started, down when UIKit hears that one has ended. Three situations can make XCTest wait.

- **A start comes twice, or only after its end.** Core Animation, which runs these animations, holds some of them back, such as those that move with the system keyboard or a rotation, so that the app and the system begin together. As it lets them go, one of its own threads queues the reports of their starts for the main thread. If the main thread ends one of them at that moment, because what it moves has left the screen, both threads can queue the start, or the end can arrive first. UIKit ignores a second start, but XCTest counts it. XCTest also undoes an end that finds its count at zero, so a late start stays counted. Either way the count is one too high from then on. XCTest waits a minute before and a minute after every action, until an end without a start takes the count down again (pushing a page usually brings a few), the app is launched again or the test runs into its time limit. Recorded on simulators: a second start with iOS 27.2 and 26.5, a late one with iOS 27.2.
- **An end finds the count at zero.** UIKit reports many ends that have no start: 75 to 98 on iOS 18 as a menu opens and a row in it is chosen, on iPhones and iPads alike, and 3 to 19 as a page is pushed or popped (a page brings none on an iPhone with iOS 18). XCTest takes its count below zero for such an end, logs it, and then puts the count back. If it asks in between whether the animations are idle, it sees a count that isn't zero, so the answer waits for the next animation to end, and none begins while the test waits. One action waits a minute, and the next one usually goes on at once. Recorded in a hosted run on iPadOS 18.6. In the hosted logs of November 13 to December 5, 2026, about 520 of the 548 waits on iOS 18.6 that came alone or in twos followed an action that opens a menu; none of the 20 on iOS 26.5 did.
- **A drag preview waits for the next touch.** On iPadOS 26.5, opening a draggable game’s menu starts two basic animations, `opacity` and `uiFractionalProgress`. They stay at speed zero and time offset zero with removal on completion turned off. XCTest can spend a minute waiting after the press and another before choosing an action. The counter leaves out those held starts and their matching ends. It still counts a moving animation of either property.

In UI-testing launches on iPhone and iPad, `XCTestAnimationCount` (Debug builds only) corrects all three. Each running animation counts from its first start to its end, and no end takes the count below zero. A second or late start is left out, and so is an end whose start wasn't counted. The ends that a menu or a page brings are another kind, because UIKit reports them without an animation. They still take one off a count above zero, as they do without this code, so XCTest can still go on a little early. This is on purpose: they also free XCTest from a count that stays too high for another reason, like the hidden spinner below. UIKit still hears everything as Core Animation tells it. To do this, the code replaces two methods of UIKit's private `UIViewAnimationState` and two of XCTest's `XCTAnimationsIdleNotifier` while the app runs. If a later iOS or Xcode no longer has them, it corrects nothing, and `launches` (below) stays 0. In Xcode 26.2, 26.6 and 27.2, XCTest tells its counter nothing but these starts and ends. If a later XCTest tells it anything else, remove `XCTestAnimationCount.swift`, because the counter would not hear of it. `XCTestAnimationCountTests` checks the count in every order of up to four starts and ends. It uses stand-ins for both classes, so it can't notice a change in UIKit or XCTest.

The app logs one line in each launch in which it finds XCTest's counter, and one for each start that comes twice or late and each end that comes before its animation's start (category `XCTestAnimationCount`). `stepLog.animationCount` in `status.json` counts them for the step: `launches`, `startsTwice`, `startsAfterEnd` (including a second start that comes after the end) and `endsWithoutStart`. The start that belongs to such an early end still comes, so `endsWithoutStart` should be no larger than `startsAfterEnd`. If it is larger in a step that waits at every action, suspect the correction itself: it may have left out an end whose start was counted. An end that only finds the count at zero, like those that a menu brings, is neither logged nor counted, so these numbers say nothing about the second fault.

A wait can still have another cause: on iOS 27.2 a run waited at every action after it had pulled Home's list down, because the spinner of pull to refresh was still running, hidden, after the refresh had ended.

In the hosted iPad Messages parts, only `testPlayerSearchProfileBackAndMessageOnlyActions` launches with `--surround-messages-search-probe`. To reproduce it locally, set `TEST_RUNNER_SURROUND_UI_FULL_SIZE_IPAD=1` for this test on a full-size iPad simulator. The Debug app logs query lengths, task numbers, phases and result counts without player names or account IDs. If a search button stays unavailable, the result bundle's **Messages search loading status** attachment gives the activity indicator's label. The same indicator can also mean friends or invitations are loading.

For a failed Messages journey, look in `simulator-step-log.ndjson` for `KeyboardInvestigation` events and any SwiftUI warning about `SearchIdentity`. After focus, compare the last `player search render` length with the numbered task starts. Follow the task through debounce, lookup, response and end. A cancelled prefix is normal. If the complete query has no corresponding start, check for a SwiftUI warning at the last edit. If the task finished with results, check the displayed phase. Back can restart a task that already has results without another lookup. The supervisor uses its existing log read and retry rules.

The iPhone `activity-bar` step watches the keyboard journey in the same app process through the turn. The runner checks the declaration of `ActivityBarUITests/testTheBarHidesWithTheKeyboard` before building and passes that selector to the supervisor with `--watch-keyboard-idle`. It sets `TEST_RUNNER_SURROUND_UI_KEYBOARD_IDLE` to the method name. Only a matching launch in the UI tests forwards `--surround-keyboard-idle-probe` to the offline Debug app.

Once XCTest mentions `messages.playerSearchField` in an activity, the first app idle wait that stays quiet for 20 seconds gets a dedicated snapshot and a two-second stack sample. A slow launch still gets ordinary handling and leaves this capture available. The supervisor posts `com.honganhkhoa.Surround.debug.keyboard.snapshot` to the simulator and starts process discovery independently. The sample can run while the ordinary worker is busy or before the job's probe succeeds. It keeps normal priority through symbol lookup, with the existing 150-second limit. If the main thread cannot answer the snapshot request, a call graph may still show where it is blocked. This dedicated capture runs at most once across the step and any rerun. The test allowance, idle checks and rerun decision stay the same.

Any attempt of this journey with prolonged waits gets one of the five log reads, even if it passes. In the iPhone Activity bar diagnostics, check two places in `status.json`.

- In `stacks.captures`, find the `appIdleWait` with `keyboardSnapshot`. Its `directory` holds the sample when `rounds[0].sample.callGraph` is true. The notification's exit code tells whether the post command succeeded. Look for `snapshot begin` and `snapshot end` in the log to verify that the app responded.
- In `idleWaits.longest`, each wait with `keyboardTraceStartUTC` names the shared `xctest-idle-log-<n>.ndjson` or says why the read failed. One read can cover several waits. The first entry for the attempt gives the query. Per-wait counts start one second early to allow for console lag. Check the raw trace if a nearby request falls outside that window. It starts at the beginning of the test and extends up to 16 seconds beyond the last prolonged wait.

Compare XCTest's animation and main-loop requests and replies with the `KeyboardInvestigation` lines for search focus, Cancel, keyboard frames and visibility. The trace also holds the `XCTestAnimationCount` lines (see above). The snapshot lists timing and the nearest owning view classes for up to 40 animations attached to app layers. Finite animations get first choice of those slots. Infinite durations and indefinite repeats, such as glass matching and cursor blinking, fill any remaining slots. The summary counts both groups and reports omissions. A completed animation may still be attached. Animations in another process, including the remote keyboard, are outside this snapshot.

The slow episodes behind the iPadOS 18 Profile overruns hit hardest on screens that keep redrawing. In every compatibility scene but Quick Match's, the fixtures keep at least one Quick Match search and a hosted challenge waiting, so wherever Home is on screen its searching card, and in the New Game scenes New Game's waiting banner, each show a spinner. A spinner redraws the screen about 20 times a second, and the recording Xcode makes of each UI test takes a frame for every redraw. In three iPadOS 18 runs of October 26–28, the custom-game picker test (then `testPickerProfileSelectsOpponentWithoutReplacingEditedChallenge`, and the longer test it had been split from) ran past its 15-minute allowance. In the two runs whose result bundles were examined, it and the Rengo open-challenges test, both with two spinners on screen, answered queries an order of magnitude more slowly than the tests around them. These screens ran at normal speed in most runs, so the spinners seem to add load to a slow runner rather than cause the slowdown alone. UI tests show these spinners, and Quick Match's, stopped (`SearchSpinner`). With them stopped, the two tests the picker journey had been split into took at most 12 minutes together on a hosted iPad from November 13 to 28, 2026, and 7 at the median, so `testPickerChoicesReplaceOpponentWithoutReplacingEditedChallenge` makes their choices in one launch again.

The composer phase retains eight selected methods, and runs the whole `SuperchatCoverUITests` class too: the moderator cover focuses its reply field on every rise in regular height, so each of its journeys does. Mandatory `testKeyboardPreflightSupportsComposerInput` covers the compact Chat automatic-focus path, exact typed input, and keyboard dismissal; `testCompactChatCanHideAndShowMainBoard` retains the board hide/show journey. The redundant `testCompactChatAutomaticallyFocusesComposer` method is removed. `testVariationSharingDraftSurvivesNavigationUntilReplaced` shares one variation and takes that draft through chat selection, Analyze navigation and a Zen round trip before sharing another variation replaces it. Until November 2026 these were four journeys, each launching the app and sharing the variation again. `testAnalyzeShareComposerAutomaticallyFocusesAndAcceptsName` makes the same start and stays a journey of its own: without its declaration, main's parts would shift and the themed board-depth journey would join the own-game navigation journey in `main-3`. `testPrivateMessageProfileEntriesPreserveConversationDraft` checks that Back from a conversation opened by Profile first returns to Profile, then Profile Back restores the original Messages peer and exact unsent draft.

The two incoming-message journeys set `SURROUND_UI_MESSAGES_REPLAY_HELD=1` and release their offline replies through the test-only Replay incoming toolbar control after recording the exact pre-append reading position and `delivered:0/2` checkpoint. This keeps slow accessibility queries from consuming the fixture's setup window. Unflagged replay timing and screenshot fixtures are unchanged.

The split follows a review of six September 21–25, 2026 CI runs: iPadOS 26 composer reached its old 30-minute step cap twice, before the twelve continuity tests were added. Completed main phases took about 18–37 minutes and profile phases 30–48 minutes, leaving headroom under their existing limits. Composer logs also showed repeated XCTest animation-completion waits, including one passing test lasting over fourteen minutes. The larger budget preserves coverage during those stalls; it does not resolve the underlying stall or assertion failures. In October 2026 hosted runs, composer took about 15–27 minutes and continuity about 13–24, well inside their 41-minute deadline.

Continuity moved to two parts after the hosted runs of November 13–26. In 34 iPadOS 26 runs its single step took 27 to 43 minutes, 35.5 at the median, against the interrupt at 41. It reached the interrupt with no test failing on November 25 and 26, and once more during a rerun on November 17. Three times a stalled query or a simulator crash left its test too little time for the rerun: 105 to 346 seconds remained, and the reruns needed 300 to 463. `continuity-2` takes every second declaration of `GameContinuityUITests`, starting with the second, and `continuity-1` the rest, each under the 41-minute interrupt the whole phase had. Replayed over the runs of November 20–26, the two parts' tests take 13.9 and 20.6 minutes at the median on iPadOS 26, and 10.6 and 14.9 on iPadOS 18; with every test at its slowest in those runs, 20.5 and 30.1 minutes on iPadOS 26. Part 2 holds the longest journey, `testOwnGameSwitchingKeepsIndependentChatDrafts`, which took up to 593 seconds there, so a median part 2 leaves about nineteen minutes for a rerun. The `continuity` phase still runs the whole class in one step for local runs.

The main, Profile, and Messages parts follow a review of October 17–24, 2026 CI runs. Their single 60-minute steps were full or nearly full: the iPadOS 26 Messages suite needed about 63 minutes, and Profile steps took 36–60 minutes. By October 24 the main suite had grown to 183 tests: 58 minutes of test time on iPadOS 26 and 50 on iPadOS 18. Most Messages steps and that day's iPadOS 26 main step reached the limit, and three times xcodebuild was stopped while it was still writing its result bundle, so the artifact upload failed. Without a simulator crash, hosted runs on October 24–25 took 17–34 minutes per part, except iPadOS 26 `main-1` and `main-2`: 39–41 minutes for `main-1` once 3ddae84 added the theme-picker journeys, and up to 42 for `main-2` in a run with failures. Those two leave little room under the 46-minute deadline described above. Their jobs bound the simulator keyboard setup to 10 minutes and each build or unit-test step to 20, and each job limit exceeds the sum of its step limits by five minutes for checkout and upload, so setup cannot cut a test part short.

Main moved to three parts after thirteen CI runs of October 26–28. Its tests took 64–90 minutes on iPadOS 26 and 52–64 on iPadOS 18, apart from one slower iPadOS 18 run whose part 2 reached the deadline with tests left to run. In two parts, that left too little time before the deadline to rerun a failed test: in 6fc5bde's run, iPadOS 26 `main-2` could not rerun a query timeout because 256 seconds remained and the rerun needed 314. In the main and Profile parts of October 26–28, up to 90 seconds passed before a part's first test, and, in parts with a failure, up to 148 seconds after its last before the supervisor decided on a rerun; in that longest case, `xcodebuild` spent 109 seconds writing its result bundle. Replayed over those thirteen runs, the tests of each of main's three parts take 18–26 minutes at the median, so a median part leaves about 17 minutes for a rerun. The slowest replayed part is part 2 of the slow iPadOS 18 run, with at least 35.5 minutes of tests, counting the test still running at the deadline for as long as the log shows it running and the tests the run never reached at its pace; it would leave about six and a half minutes.

Profile moved to three parts after 7296e1b's run, in which iPadOS 26 `profile-1` could not rerun a 626-second query timeout, because 446 seconds remained and the rerun needed 726, and `profile-2` reached the deadline without a hung test. In sixteen runs of October 26–28, Profile's tests took 40–66 minutes on iPadOS 26 and 32–46 on iPadOS 18, apart from three runs in which a test exceeded its allowance, one slower iPadOS 18 run, and 7296e1b's iPadOS 26 run, which needed more than 80. Replayed over the runs without such a test, counting each first attempt and a test that crashed or was still running at the deadline for as long as the log shows it running, the tests of each of Profile's three parts take 12–24 minutes at the median. `profile-2`, which has two of the three slowest tests, is the longest: 23.7 minutes on iPadOS 26 at the median, leaving more than 18 minutes for a rerun, and 35.4 in 7296e1b's run, leaving about six and a half. That run's failed test falls in `profile-3`, which would have left about 15 minutes, enough to rerun it.

The phase selection is centralized in `.github/ci-tools/run-ipad-ui-tests.sh` so the iPadOS 26 and iPadOS 18 lanes cannot drift. Before invoking Xcode, the runner validates each journey class and a nonempty test source, plus every individually selected preflight/composer method. A renamed class or selected method cannot silently execute in the wrong phase or leave a phase empty.

The journey suites look before they wait. XCTest's `waitForExistence(timeout:)`, and a waiter on a predicate expectation, first evaluate about a second after the call, even when the element is there or the condition already holds. In the hosted runs of November 13–27 a UI test made about 24 such waits, 99.5% of them passed that first evaluation, and the second before it was 26% of the UI tests' time. `XCUIElement.exists(within:)` looks at once and then every quarter second, as `pollUntil` does, and in `SurroundJourneyUITestCase` `waitWithFinalCheck` evaluates its predicates directly before its waiter starts. The log names each wait: "Waiting 10.0s for … to exist", or "Waiting 30.0s: Expect predicate …".

A wait that holds at its first look still takes a quarter second (`SurroundUITestCase.waitSettle`), and an element found only on a later look, which has just arrived, gets half a second. The journeys were written against waits that took a second, and lean on a pause between their steps in more places than can be listed: XCTest reports the app idle while a navigation bar, a toolbar, a sheet, a popover or the sidebar is still changing. With no pause at all, 8 of 213 journeys failed on an iPad Pro 11-inch (M4) simulator with iPadOS 18.6, and on an iPad Pro 13-inch (M5) with iPadOS 26.5 `ThemePickerUITests/testHomeAppearanceTilesKeepTheirSizeOnIPad` read a popover's position as the popover arrived, failing three times in four when run alone although two runs of every phase had passed. On iPadOS 18.6 a sheet's Done was tapped as the sheet rose and did nothing (`ProfileUITests/testIPadAccountSheetsShareEntryPointsAndPreserveSelectedTab`), Back was tapped as the next screen replaced it (the same theme picker journey), and text typed into a composer just focused did not arrive (`GameContinuityUITests/testOrdinaryChatDraftAndChannelSurviveLayouts`); on iPadOS 27.2 a tap a fifth of a second after a profile's About row appeared did nothing, once (`MessagesNavigationUITests/testMessageInboxAndRequestProfileAboutEntryPoints`). With the quarter second, every iPad journey passed on both simulators: 216 on iPadOS 26.5 and 213 on iPadOS 18.6.

On the iPad Pro 13-inch (M5) simulator with iPadOS 26.5, the `continuity-1` and `activity` phases took 876 seconds before the change and 507 after it, and in a run of every iPad phase 5,452 of 5,484 waits found their condition at the first look. Hosted runners gain less, because each of their queries takes longer.

Mac Catalyst keeps XCTest's waits (`SurroundUITestCase.waitsLookFirst`): the journeys were not run there at the new pace. `TEST_RUNNER_SURROUND_UI_WAITS=xctest` gives one run XCTest's waits on any system, to tell whether a failure comes from the pace; `look-first` gives the Mac the new ones.

A wait takes XCTest's "cannot tell" for "not yet". When XCTest cannot work out a point to hit on an element, `isHittable` answers no and also records a failure of its own, "Failed to determine hittability of …: Activation point invalid and no suggested hit points based on element frame", which ends a journey. That happens to an element that is in the accessibility tree but not placed yet: its snapshot has no activation point inside its frame and no visible frame. In `SurroundUITests/testIPadLandscapeSidebarChoiceSurvivesGames` on a hosted iPadOS 26.5 runner, a wait's first look read a game's Back button 3.2 seconds after the tap that opened the game, while the navigation bar was still drawing its buttons in; a second later the button stood at its place (December 2026). XCTest's own waiter had recorded the same failure for Analyze's share button on iPadOS 18.6 twice in November: three cases in 75 hosted runs. While `waitWithFinalCheck` or `pollUntil` runs, `SurroundUITestCase.record(_:)` leaves that one failure out (`whileWaiting`), and the look it came in decides nothing (`look`): the wait looks again, whether it is for an element to become hittable or to stop being hittable. XCTest's "no" is no answer there. Taken as one, it passed a wait for a row to stop being hittable at once, although the row stayed hittable. The log names each such read when the wait ends: "A wait left out XCTest's failure once; that look decided nothing: Failed to determine hittability of …". An element that never becomes hittable, or that XCTest can never read, still fails its wait, with the journey's own message. Every other failure is recorded as it came, and a hittability read outside a wait keeps XCTest's failure. `XCTExpectFailure` cannot do this: with `continueAfterFailure` off, a failure it matches still ends the test where it is, and the test counts as an expected failure, so the rest of the journey goes unrun without a failed test.

To provoke XCTest's failure on a local simulator, attach `lldb` to the test runner (`SurroundUITests-Runner`) with a breakpoint on `-[XCElementSnapshot hitPoint:]` for the snapshot with the element's identifier, and for that one read return nil from `-[XCElementSnapshot activationPoint]` and an empty array from `-[XCElementSnapshot suggestedHitpoints]`; XCTest's own code does the rest. On an iPad Pro 13-inch (M5) simulator with iPadOS 26.5 the journey above then failed at the hosted runner's line before the change and passed after it, at its first look and, with `TEST_RUNNER_SURROUND_UI_WAITS=xctest`, inside XCTest's waiter. With every read of the button failed it failed after its 30 seconds with "Expected Back to active games to be hittable", and a plain assertion failure was recorded the same before and after the change. A wait for the game's row on Home to stop being hittable, with its first read failed, timed out as it does unprovoked, through a first look, XCTest's waiter and `pollUntil`.

Two shared helpers decided from one look just after a push or a pop, and failed without the old pause on iPadOS 18.6 and 27.2; both now wait for the bar to settle. `showIPadSidebar` took the sidebar's toggle by its index while the leaving screen's toggle was still listed, so the tap found no such element, or found no toggle yet just after a pop (`ActivityBarUITests/testTheNowSectionLeavesOutTheGameOnScreen` and `testTheNowSectionShowsTwoRowsAndAllActivity`). It now takes the toggle once as many are listed on three looks in a row. `activateZenControl` looked once for the Zen button, before the toolbar had its items, and went to an overflow menu that a wide bar doesn't have (`GameControlUITests/testZenShowsOnlyAnotherLiveGameOnYourMove`, `SurroundUITests/testTheBarsLiveGameUsesHomeNavigationStack`). It now gives the button two seconds.

On an iPad Pro 13-inch (M5) simulator with iPadOS 27.2, two journeys fail at XCTest's pace too, so not for the waits: `ProfileUITests/testFriendRequestRemainsUsableInDarkModeAtLargestDynamicType`, where the confirmation sheet's actions scroll view has no visible frame when the journey swipes it, and `MessagesNavigationUITests/testShortHistoryIncomingMessagesFollowLatestWithSoftwareKeyboardAndDraft`, which passed in one run of every phase and failed in every run after it.

Wait for an element in a journey suite with `exists(within:)`. Before any phase, the runner refuses a UI test source that calls `waitForExistence(`, unless it is one that keeps XCTest's waits: `SurroundUITestCase`, the App Store and compatibility capture suites, which derive from it, and the opt-in audits and the Duo, scene activation and sidebar keyboard suites, which CI skips. The capture suites' waits did not change, so their captures keep their timing. (Since then `CompatibilityScreenshotTests` gives a scene up to a minute to appear after a launch: CI's main iPad jobs launch the app for the first time there.) The opt-in suites' own waits did not change either, but they share the journey helpers, whose waits are now the shorter ones.

A shorter wait covers less of a read that comes too early. After a command posted to the app, or any change that arrives a moment later, wait for the value the test goes on to assert, not for a state that already held. An offline Send button is disabled with an empty draft too, so its "Reconnecting…" value is what to wait for, with `waitForValue`; a frame read just after a transition is polled for until it comes to rest, as `GameContinuityUITests/testEstimateLeadSurvivesChatAndClearsBackToTurn` does for a clock card's height after Chat closes.

`GameContinuityUITests` runs in the isolated `continuity` phase, which CI runs in two parts after the composer tests. Only checks that need compact/regular transitions opt into the Debug-only `--surround-game-layout-transitions` harness, which changes the existing game route between regular width and a 430-point compact layout without changing its identity. These checks cover chat variation and move-preview exits, an ordinary draft and selected channel with active or dismissed keyboard focus, a frozen sharing draft and marked analysis session, and the preferred Forward branch after backing up. The harness changes the production layout inputs while retaining the board and composer in stable layout slots. Its compact top-leading control overlay leaves the native mode buttons exposed; it does not simulate a physical fold or establish system sheet/toolbar adaptation. Rematch sheet retention and native device-pose behavior still require a Device Hub transition check. For that manual check, `--surround-rengo-game` adds generated teammates to the primary offline compatibility game, allowing team details and panel continuity to be exercised without a live game. Normal screenshots are unchanged unless the flag is supplied.

Other continuity checks use the native offline game or Home fixture without the layout harness. They verify that profile/tab navigation and an ordinary-chat Zen round trip retain drafts without automatically reopening the keyboard. The largest Dynamic Type check rotates the native fixture through both regular orientations, verifies that the square board and the chip in the main action's place fit without overlapping, then taps the chip and confirms the current board is restored. Explicit Analyze exits are checked in the native regular layout and the harness's compact layout, separately from state-preserving layout transitions.

While the board shows something other than the game, a chip stands in the main action's place (`GameControlRow`) and a tap on it brings the game back: `game.chat.preview.return` for a variation or an earlier move picked in chat, `game.estimate.clear` for a score estimate. Its VoiceOver label names what shows and then what the tap does ("Estimate, Clear estimates"), so tests find the chip by identifier, never by label. The captions "Variation" and "Estimate" are reserved with each phase's action labels, so the row keeps its width when the chip comes and goes. A "Move 388" wider than that slot steps down to fit it (padding, then 85% and 70% text, then a glyph) instead of widening the row, and where even the glyph is wider than its column at the largest text sizes, it shrinks. In Analyze, More › Estimate score (`game.analyze.estimate`) estimates the selected position: the bar's editing tools give way to a chip with the lead (`game.analyze.estimate.clear`), the arrows stay, and the estimate follows the selection. Where the bar is short the chip gives up its glyph, then text size, so a lead or "Even" is never cut; VoiceOver reads "Calculating score…" while it waits. That estimate is drawn on a copy of the position (`AnalysisEstimate`), so the game's own position, its clocks and every other window never carry it. `GameControlRowMetricsTests` covers the reservation and measures each chip's narrowest form against its narrowest place, in every language for "Even" (the chips' views live beside `GameControlRowMetrics`, which the unit tests compile); `GameControlStateTests` covers the estimates' lives, and `BoardPositionTests` the copy and the indicator plan. The game's own estimate is stored on its position, which every window on the game shares and Analyze shows at the latest move. Analyze's board neither draws it nor waits on it (`BoardView.showsEstimate`). When Analyze takes the board, on entering, on coming back from Zen, which keeps Analyze open beneath it, or when the game changes under it, a screen ends its own estimate, if nothing has replaced or cleared it since, and one still on its way (`GameControlState.endOwnEstimate`); one another window asked for stays with that window, even where it equals one this screen made before. A variation or a move picked in chat, and the Estimate chip's tap, clear the game's estimate and drop one still on its way (`GameControlState.clearEstimate`). The estimator cannot be stopped once it runs, so queued work whose subscriber has gone is skipped (`BoardPosition.estimateTerritory`): stepping through moves in Analyze estimates the position still selected, not each one passed. A lead is counted as the final score is (`OGSGame.estimateScoring`): White's points for a handicap where the rules score them, and under territory counting (Japanese, Korean) each stone on the board gives its opponent a point back and the prisoners taken are added, as the web client's `adjust_estimate` does. `GameScoringTests` holds the two together on boards with more black stones than white, prisoners and a dead stone. An ownership square gives way to a variation's move number, an annotation or an undo glyph on its point (`BoardIndicatorPlan.squareHiddenPoints`), so an Analyze estimate over a side branch leaves its numbers readable. `GameContinuityUITests/testAnalyzeEstimateFollowsTheSelectionAndEndsWithAnalyze` follows an Analyze estimate through the arrows and out of Analyze; `testAnEstimateMadeInZenEndsWhenAnalyzeComesBack` estimates in Zen over an open Analyze and checks that Analyze takes stones again when Zen ends; and `testAnalyzeLeavesAnEstimateItDidNotAskFor` opens Analyze over a fixture's estimate, which stands for another window's, plays a stone and finds the estimate still there after Analyze. `GameControlUITests/testAnEstimateLeftOnAGameEndsWhenAnalyzeComesBackToIt` estimates one correspondence game, opens Analyze on the other and switches back with Analyze still open, which a switch between games of one speed keeps: leaving Analyze there finds no estimate. The opt-in `ArtboardPhoneAuditTests/testShowingChipStates` captures each chip for review: an estimate in both phone orientations and in Zen, a chat variation and a move, and the Analyze chip. Where a column is too narrow for a caption at the largest text sizes, the chip shows a glyph in its place (a numbered stone for a variation), which `testChatPreviewFitsLargestDynamicTypeInBothRegularLayouts` captures in iPad portrait.

`GameContinuityUITests/testOwnGameSwitchingKeepsIndependentChatDrafts` opens two generated own correspondence games through Home and the in-game control's popover. It checks exact, independent Chat and Personal drafts across game switches, the main-channel selection and dismissed keyboard on return, and continued editing of a restored draft. The test uses offline fixtures and never submits a message.

To check the first draft on iPadOS 18, run `testMoreMenuExposesOfferedUndoWithoutChangingGame` followed by `testOwnGameSwitchingKeepsIndependentChatDrafts` in the same serial test run. The More menu test should terminate the app before restoring portrait. In two CI failures with the reverse order, the simulator relaunched the app between tests. XCTest terminated that extra process at launch, but the simulator still sent all 15 characters of `1firstGameDraft` to it. The live field had keyboard focus and stayed empty.

`GameContinuityUITests/testALinkToTheSameGameInAnotherTabKeepsItsChat` opens one of the user's own games by a link in Public games, and by a second link in Home. The two pages share the game's chat. The draft begun on the first page must show on the second, take more text there, lose the keyboard at a tap outside, and go with Send: the app empties the field once it has handed the message to the socket, so this needs no answer offline. Back must then lead to Home, which tells the two pages apart. The first page is still open in Public games, and its chat must take a new draft there. Until December 2026 the chat of the second page was dead, as the page that was left ended it: seen on simulators with iOS 18.6 and 26.5. With 27.2 this test passes without the fix too.

`GameContinuityUITests/testBackToHomeAndReopeningOwnGameKeepsChannelDrafts` uses the normal Home route to enter an own game, prepare distinct Chat and Personal drafts, return with Back, and reopen the same game. It checks the exact drafts, main-channel privacy, dismissed focus, and a continued edit across a second Back/reopen. It exercises in-memory draft ownership above the game route while the app stays running, using offline fixtures without submitting a message.

`GameContinuityUITests/testALongChatKeepsItsPlaceAcrossNativeRotation` and `testEarlierMessagesOfALongChatJoinAsTheReaderGoesBack` open the fixture game with `--surround-long-chat`, which adds 240 messages of different lengths to its chat. The first turns the device twelve times, at the latest message and at two older places, and checks that the reader's message is still on screen. Chat's rows used to be lazy, and when an iPhone turned, their estimated heights could move the list back and forth. The reader lost their place, Chat came back empty (on iOS 18 and 26), or the app hung on a full core and answered nothing (on iOS 26). The hang needs accessibility to be on, as it is in every UI test; the empty list does not. The second test goes back past the messages Chat lays out when it opens, the latest 50 to 59. It checks that earlier ones join without a gap and without moving the messages under the finger, that one swipe does not run on to the start of the chat, and that Chat reopens at the same older message. `testNamesInALongChatOpenTheirProfiles` opens the same chat and taps the middle of each player's name in sight, which iPadOS 18 used to give to nobody where free space is above the name. `ChatLogWindowTests`, `ChatLogSnapshotTests` and `ChatLogPlaceKeeperTests` cover which rows there are, also while a chat's lines come one by one or some are gone, when one is drawn again, how the list moves with rows that join above the reader, which lines count as on screen until the list has moved, that Chat learns where the list is after every change, and for how long after Chat moves the list its moves are still Chat's. `GameChatEndTests` covers which moves of the list are the reader's, also those without a touch: the status bar, VoiceOver and a keyboard's keys report no scroll phase. `GameTests` covers a reconnect, after which OGS sends the whole chat again: the lines from before still show until they are back, new ones show at once, and those that are gone for good go after a while. `OGSServiceEventTests` checks that this wait ends with the game's connection, however soon the next one comes, and never begins on one without the chat.

`GameContinuityUITests/testNativePhoneLandscapeLargestTextKeepsBoardAndActionsResponsive` uses a native phone window without the layout harness. It rotates the offline game into landscape at the largest accessibility text size in dark appearance, requires a usable square board and visible action controls, then verifies a responsive Zen round trip with the same board position. Successful and failed geometry checks retain scoped screenshots and accessibility evidence. `GameDetailLayoutTests` also rejects empty board/action slots for the corresponding landscape proposals.

`GameContinuityUITests/testGameDetailFitsAResizedWindowAfterAKeyboardInAnotherTab` turns an iPad from landscape to portrait, raises and dismisses a docked software keyboard on Messages, resizes the window to 375 × 548 and opens the live game from the Activity bar on Home. Game Detail's layout frame must end inside the window. During that push, iPadOS 26.5 and 27.0 give the navigation stack's hosts a stale keyboard region taller than the window. Game Detail ignores keyboard regions, so until its host stopped tracking one it was laid out 541 points tall in the 549-point window, with its bottom actions below it. iPadOS 26.1 lays it out normally. The test skips before iPadOS 26, whose app windows do not resize, and when no docked software keyboard appears. On iPadOS 26.5, XCTest's typing raises a docked keyboard even with the simulator's hardware keyboard attached; iOS 27 simulators keep the hardware keyboard, so disable hardware keyboard attachment there first. iPadOS keeps the size a window was resized to and gives it back on a later turn to portrait, even after a double tap filled the window. So the test restores the full-size window after its own turn, and its teardown grows the window back with its grabber before filling it; without that, the cases after it on CI's iPad Pro 13-inch ran in the narrow window.

`GameDetailLayoutTests` checks square board bounds, active Duo division avoidance, clock pairing, measured action-label fit, portrait Analyze bottom spacing, and compact/regular keyboard composer placement. It also shows the panel slot that Analyze and chat share in a window of its own: an arriving panel must take taps before it has settled, and a leaving one must keep its frame and take no taps, or go at once when asked. On a Mac without a scene those three tests skip. Native rotation coverage in `GameContinuityUITests` checks retained marked analysis and chat drafts through the toolbar toggles. Geometry tests do not establish Liquid Glass appearance; verify that visually on an iOS 26+ simulator or device.

`GameDetailClockStateTests` checks the read-only display projection for the supported time systems, pre-start and first-move clocks, pauses, sudden death, disconnection snapshots, confirmed scoring marks, and finished results. For native visual review, add `--surround-game-detail-clock-state <state>` to an offline `active-game-board` compatibility launch. Supported states are `byoyomi-main`, `byoyomi-overtime`, `sudden-death`, `fischer`, `canadian-main`, `canadian-overtime`, `simple`, `absolute`, `untimed`, `not-started`, `first-move`, `paused`, `disconnected` (opponent auto-resign countdown), `stone-removal`, `finished-points`, `finished-resignation`, `finished-timeout`, `draw`, `annulled`, and `canceled`, plus `estimate-white`, `estimate-black`, and `estimate-even` for deterministic +3.5 White, +0.5 Black, and tied estimates. These estimate fixtures keep Black’s clock running and leave the authoritative score untouched. This opt-in flag leaves the default screenshot scenes unchanged. `GameContinuityUITests/testEstimateLeadSurvivesChatAndClearsBackToTurn` checks the full clock, the portrait Chat title chip, and restoring the turn status after Clear estimates; its screenshots retain each state for visual review.

The pending-move/pass journey verifies the confirmation can be dismissed without changing the game and that a tentative move survives native rotation with Submit still available. The offline UI transport leaves game commands unanswered except for the scoring review fixture’s local change to the marks. The service and state tests cover authoritative submission and recovery. Playback coverage includes Back to live while checking that editing and sharing controls remain absent.


`GameControlStateTests` drives scoring deadlines, disconnections, and refresh responses without wall-clock waits or live commands. Recovery must never replay a scoring command or unlock from cached overview data; a fresh authoritative game snapshot or live scoring-phase exit unlocks controls, including updates delivered without a manual refresh. Explicit refresh retries start a new bounded recovery episode, while automatic recovery remains coalesced. Toggle confirmations match only the requested intersections so unrelated concurrent markings cannot leave controls waiting. `AppReviewPolicyTests` separately verifies that abandoning move observation releases its pending token without recording success or failure.

CI runs these journeys on both iPadOS 26 and the latest installed iPadOS 18 runtime. To reproduce the minimum-OS lane locally, substitute `18` in the simulator selection commands above. All minimum-OS CI jobs run on `macos-15` and explicitly select Xcode 26.2. The `minimum-ios-18` job retains its unit and profile UI result bundles in the `surround-ios-18-test-results` artifact; the `minimum-ios-18-ui-tests` job retains main UI results in `surround-ios-18-ui-test-results`. The `ipad-composer-ui-tests` matrix stores preflight, composer, and continuity bundles in separate `surround-ipad-26-composer-continuity-test-results` and `surround-ipad-18-composer-continuity-test-results` artifacts.

For keyboard layout failures, match the device model as well as the runtime reported in the result bundle. An 11-inch iPad in landscape can exhaust chat space that remains available on a 13-inch iPad. The Zen round trip in the variation-sharing journey verifies that leaving Zen restores the automatically focused composer with its exact draft name, sharing status, and frozen 120-point preview, retaining a screenshot and accessibility hierarchy in that state. Keyboard dismissal remains covered by the separate preflight and composer interaction journeys.

On iOS 27 a SwiftUI `Menu` item wrapped in a `Section` loses its accessibility identifier and value and keeps only its localized label. Separate the groups of such a menu with `Divider()` wherever a test has to resolve an item without knowing the running language: it draws the same separators in the same places and keeps the identifiers on every runtime. The Analyze actions menu does this because the App Store capture runs in fifteen languages and matches on identifiers alone. `SurroundUITests` pins itself to English and resolves a menu item by identifier or, failing that, by the title of an element that has none, which covers both Mac Catalyst's `NSMenuItem` titles and the still-sectioned game actions menu.

### Opt-in push notification test

`PushNotificationUITests` follows a real push through a simulator: the app registers with a companion server on the same Mac, that server sends through Apple's sandbox, the notification service extension rewrites the text, and a tap on the banner opens the game, from the background and from a closed app. Both cases wait for the game's Options button to become tappable and check that the intended game is still open before capturing it. The test skips unless `TEST_RUNNER_SURROUND_PUSH_TEST_SERVER` names its server, so CI never runs it: hosted simulators cannot reach Apple's push service. The runner that starts the servers and holds the push key is not part of this repository.

It launches the app without `--surround-ui-testing`, because the offline run leaves notifications out. Instead, a Debug simulator build reads the addresses of a stand-in for OGS and of the companion server from the app group (`LocalPushTestServers` in `OGSService.swift`), so the extension and a launch from a banner use them too. Only `http://127.0.0.1:<port>` is accepted. The two count only together: if one is missing or refused, the app uses the real OGS and no companion service, so nothing is registered. Build with signing on: `CODE_SIGNING_ALLOWED=NO` leaves out the entitlements for push and the app group.

#### Signed Mac fixture

For a local Catalyst delivery check, build the Surround Beta scheme in Beta
Debug with `SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SURROUND_MAC_PUSH_TEST`.
Use development signing and a separate, disposable product directory. This
mode requires the Beta bundle identifier and the sandbox push entitlement.
Ordinary Beta builds have no companion service and ignore the fixture.

The local runner starts both servers and adds a `SurroundMacPushTest`
dictionary to the temporary app's Info.plist **before signing**. Its `ogs`
and `companion` strings must name distinct HTTP ports on 127.0.0.1.
`expires` is a short-lived Unix timestamp. `config` is JSON data for a
synthetic signed-in `OGSUIConfig`, and `session` is that fixture's session
string. Never use a real account. The app uses a separate preferences
suite and ephemeral OGS cookies, including on a cold launch. The sender
alone holds the sandbox signing key.

Check one registration, the plain alert and its game after a click. Cover
the background, a closed app, and foreground windows with and without
in-app activity. Compare the Dock badge on delivery to the count after
refresh. A fresh overview reasserts the number of correspondence games
requiring action, even if the app last wrote the same count. An empty
list or logout clears it. Run these checks locally on an unlocked Mac.

Quit with one correspondence move due and reopen the same signed app.
Check the visible Dock tile before quitting, after the first game list
returns and after playing the move. It should show 1, then 1 again,
then no badge. A successful badge write can leave a new tile blank.
During scoring, compare the player's acceptance with the proposed dead
stones. The clock alone does not tell you who needs to review the score.

### Opt-in animation-stall diagnostics

For a focused reproduction, a Debug app built for it can log draft creation, focus requests, keyboard notifications, and composer/Analyze-menu appearance and frame changes. Only a build that sets the `SURROUND_ANIMATION_DIAGNOSTICS` compilation condition compiles these diagnostics. Their view modifiers change a view tree even while switched off (see [Debug and Release view trees](#debug-and-release-view-trees)), so an ordinary Debug build has none of them. In such a build, tracing requires both the offline UI-test launch argument and `--surround-animation-diagnostics`; the test runner forwards the latter only when its `SURROUND_UI_ANIMATION_DIAGNOSTICS` environment variable equals `1`. Products built without the condition never trace silently: the test fails before it launches the app, and a Debug app launched with the argument stops. A Release build that sets the condition does not compile. The logs contain event metadata rather than chat contents. Appearance callbacks and observation identifiers describe SwiftUI observations; they do not prove that a UIKit menu presenter was destroyed.

Build the diagnostic products into derived data of their own, so that the shared build above stays an ordinary one. Then prepare a separate test configuration alongside the generated `.xctestrun`, preserving its relative product paths. Boot the simulator first: the collector reads its log from the start, and without a booted simulator it records only that failure in `status.json` while the test still runs.

```sh
xcrun simctl bootstatus "$simulator_id" -b
diagnostic_derived_data="$(.github/ci-tools/run-ipad-ui-tests.sh derived-data-path "$simulator_id")-AnimationDiagnostics"
xcodebuild build-for-testing \
  -scheme Surround \
  -project Surround.xcodeproj \
  -configuration Debug \
  -destination "platform=iOS Simulator,id=${simulator_id}" \
  -derivedDataPath "$diagnostic_derived_data" \
  -parallel-testing-enabled NO \
  -enableCodeCoverage NO \
  -only-testing:SurroundUITests \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SURROUND_ANIMATION_DIAGNOSTICS'
diagnostic_products="${diagnostic_derived_data}/Build/Products"
python3 - "$diagnostic_products" <<'PY'
import plistlib
import sys
from pathlib import Path
products = Path(sys.argv[1])
sources = list(products.glob("Surround_*.xctestrun"))
assert len(sources) == 1, "Expected one generated Surround test configuration"
configuration = plistlib.loads(sources[0].read_bytes())
configuration["SurroundUITests"].setdefault("EnvironmentVariables", {})[
    "SURROUND_UI_ANIMATION_DIAGNOSTICS"
] = "1"
(products / "AnimationDiagnostics.xctestrun").write_bytes(plistlib.dumps(configuration))
PY
diagnostic_output="TestResults/AnimationDiagnostics-$(date +%Y%m%d-%H%M%S)"
python3 .github/ci-tools/diagnose-ipad-animation-stalls.py \
  --simulator "$simulator_id" --output "$diagnostic_output" -- \
  xcodebuild test-without-building \
  -xctestrun "$diagnostic_products/AnimationDiagnostics.xctestrun" \
  -destination "platform=iOS Simulator,id=${simulator_id}" \
  -parallel-testing-enabled NO \
  -test-timeouts-enabled YES \
  -default-test-execution-time-allowance 240 \
  -maximum-test-execution-time-allowance 240 \
  -only-testing:SurroundUITests/SurroundUITests/testShareVariationUsesSelectedChannelAndStaysInChatAfterSending \
  -resultBundlePath "${diagnostic_output}.xcresult"
```

The wrapper preserves Xcode's exit status and writes raw console output, a bounded simulator log stream, and collector status into a fresh output directory. The first animation-completion warning in any test, or the first app-idle wait exceeding 15 seconds after a Share action, triggers one early screenshot and stack samples of the selected simulator's app and UI-test runner. Collection errors are retained in the status files. When the command finishes, `status.json` also pairs XCTest's in-app animation-idle requests with their replies from the simulator log, per app process, and lists each unanswered request with the UIKit input transitions just before it and the delay until XCTest's next in-app activity; compare that list with the console's animation-completion warning count. Collection does not query the accessibility hierarchy, dismiss the keyboard, or stop the app or runner. The diagnostic example limits each test to four minutes; normal CI allowances remain unchanged.

Use a dedicated simulator when comparing traces, and record its runtime, Xcode version, and keyboard setup. Run at most three isolated attempts initially; if they all pass, run the existing eight-test composer selection once to check suite-state dependence. The runner's composer phase reruns a crash or query-timeout victim, so look for its `[SurroundCI]` lines or a `rerun` entry in its `-Diagnostics/status.json` before trusting a pass. Inspect the first captured stall before expanding the run. Passing traces help establish the normal event order but do not demonstrate that an intermittent stall is fixed. Tracing itself can affect timing, and the diagnostic build's view tree is not the one that ships, so any resulting behavioral fix also needs verification with an ordinary build.

## Deployment target validation

The iPhone and iPad app, widget, and notification extensions support iOS 18.0. The Mac Catalyst app and its embedded widget continue to require macOS 26. The project expresses the latter as an SDK-qualified iPhone deployment-target override, so validate the generated bundle metadata instead of adding a manual Info.plist key.

Both test bundles carry the same SDK-qualified override. The `Surround` scheme's test action builds every testable for whichever destination is selected, and `-only-testing` narrows what runs rather than what builds, so a Mac Catalyst destination always compiles `SurroundTests` and `SurroundUITests` against the macOS 26 `Surround` module. Without the override those targets compile for iOS 18.0 and the build fails with `compiling for iOS 18.0, but module 'Surround' has a minimum deployment target of iOS 26.0`. Marking a test target as unsupported on Mac Catalyst does not exclude it: the scheme still builds it, against the iOS SDK, where it then fails to resolve the `Surround` module. Keep the override on both test targets.

Build both iOS configurations into a new derived-data directory:

```sh
validation_path=".build/DeploymentTargetValidation-$(date +%Y%m%d-%H%M%S)"
xcodebuild build \
  -scheme Surround \
  -project Surround.xcodeproj \
  -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$validation_path" \
  CODE_SIGNING_ALLOWED=NO
xcodebuild build \
  -scheme 'Surround Beta' \
  -project Surround.xcodeproj \
  -configuration 'Beta Debug' \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$validation_path" \
  CODE_SIGNING_ALLOWED=NO
```

Every generated iOS `.app` and `.appex` bundle must report `MinimumOSVersion` as `18.0`:

```sh
find "$validation_path/Build/Products" -type d \
  \( -name '*.app' -o -name '*.appex' \) -print0 |
while IFS= read -r -d '' bundle; do
  minimum_version="$(plutil -extract MinimumOSVersion raw "$bundle/Info.plist")"
  printf '%s\t%s\n' "$minimum_version" "$bundle"
done
```

Run the unsigned Catalyst build into a separate new directory:

```sh
catalyst_validation_path=".build/CatalystTargetValidation-$(date +%Y%m%d-%H%M%S)"
xcodebuild build \
  -scheme Surround \
  -project Surround.xcodeproj \
  -configuration Debug \
  -destination 'generic/platform=macOS,variant=Mac Catalyst' \
  -derivedDataPath "$catalyst_validation_path" \
  CODE_SIGNING_ALLOWED=NO
```

The generated Catalyst app and widget must report `LSMinimumSystemVersion` as `26.0`:

```sh
find "$catalyst_validation_path/Build/Products" -type d \
  \( -name '*.app' -o -name '*.appex' \) -print0 |
while IFS= read -r -d '' bundle; do
  info_plist="$bundle/Contents/Info.plist"
  minimum_version="$(plutil -extract LSMinimumSystemVersion raw "$info_plist")"
  printf '%s\t%s\n' "$minimum_version" "$bundle"
done
```

## App Store screenshot capture

The `AppStoreScreenshots` scheme and test plan capture submission-ready, localized screenshots from deterministic offline fixtures without contacting OGS.

Run the complete matrix from the repository root with Xcode 27 or newer, the pinned iOS 27.0 simulator runtime unless deliberately overridden, `jq`, `plutil`, `uuidgen`, Swift, and `sips`:

```sh
output_path="/private/tmp/Surround-AppStore-$(date +%Y%m%d-%H%M%S)"
.github/ci-tools/capture-app-store-screenshots.sh \
  --output "$output_path"
```

For a quicker single-localization run, pass the exact test-plan configuration:

```sh
output_path=".build/AppStoreScreenshots-en-US-$(date +%Y%m%d-%H%M%S)"
.github/ci-tools/capture-app-store-screenshots.sh \
  --output "$output_path" \
  --locale en-US \
  --keep-simulators
```

`--locale` is repeatable. When it is omitted, the runner captures all fifteen supported localizations.

The output path must not already exist. Reusable build products default to the gitignored `.build/AppStoreScreenshotDerivedData` directory; pass `--derived-data` only to put that cache elsewhere. The runner:

- uses the pinned iOS 27.0 runtime by default and fails if it is unavailable unless `APP_STORE_IOS_RUNTIME` deliberately selects another installed runtime;
- selects an accepted 6.9-inch iPhone and 13-inch iPad from that runtime as device-type templates without booting or modifying them, then creates fresh disposable simulators for capture;
- pins the status bar for repeatable output;
- runs the selected test-plan configurations (`en-US`, `fr-FR`, `de-DE`, `ja-JP`, `vi-VN`, `th-TH`, `zh-Hans-CN`, `zh-Hant-TW`, `ko-KR`, `es-ES`, `es-MX`, `pt-BR`, and `pt-PT` by default);
- captures nine portrait iPhone scenes, one landscape iPhone themes scene, and ten landscape iPad scenes per locale;
- features Christmas Keepsakes (Raked Garden before 3.0.1) in Game Detail for `06-themes` on iPhone (landscape, Zen mode) and `04-themes` on iPad (landscape, default mode, no Chat or Analyze panel, collapsed app sidebar), replacing the former Zen screenshots;
- shows no waiting challenge or Quick match search while capturing `11-messages`, so the iPad sidebar's Activity panel stays empty beside Messages;
- selects the theme in a separate isolated app launch and returns subsequent scenes to the standard theme;
- captures the approved five-message English conversation and native composer in `11-messages`, replacing iPhone Preferred Settings and iPad Open Challenges while preserving ten sources per family;
- keeps the iPad app sidebar visible except in the themes scene (the Home Screen widget is captured from SpringBoard);
- exports named XCTest attachments and uses Image I/O to bake attachment orientation into the pixel raster;
- writes neutral orientation metadata (`1`) and current pixel dimensions;
- validates screenshot count, ordering, PNG format, dimensions, orientation metadata, and absence of an alpha channel; and
- deletes the disposable simulators during teardown, including after a failed capture, without changing the template simulators, unless `--keep-simulators` retains them for separately reviewed cleanup. The retained devices are shut down, and `simulators.tsv` records their exact UUIDs and names even if capture fails.

The complete fifteen-locale run produces 300 validated PNGs; an English-only run produces 20. Review `index.html` in the output directory before uploading. Final PNGs are in `screenshots/<locale>/iphone-6.9/` and `screenshots/<locale>/ipad-13/`; the result bundle, raw attachments, metadata, and `xcodebuild` log are retained beside them. Promotional framing may use a landscape canvas for the iPhone theme card. The public iPhone family explicitly allows its approved base size and exact transpose in one set; opted-in manifests record and verify dimensions for each image. Other families retain uniform dimensions. Duo publishing uses the separate admitted selected-handoff route; size support alone does not qualify operator-observed captures. See the [tool contract](.github/ci-tools/AppStoreConnectTool/README.md) for its GET-only inspection, offline dry run and exact-digest publishing boundaries.

For a prospective Duo widget diagnostic, explicitly select `AppStoreScreenshotTests/testDuoWidgetQualification` on the owned Closed outer portrait device and opt in with `TEST_RUNNER_SURROUND_DUO_WIDGET_QUALIFICATION=1`. It is separate from the standard capture plan. After seeding the offline fixture, it terminates the app and waits for `.notRunning` before querying SpringBoard; a global Home press can leave Duo's SDK screenshot on an inactive app display. It records all current, stale and unready widget identifiers, checks the current token/locale/expiry, and emits separate Home-transition and readiness signals for independently enumerated native-display diagnostics. These observations can establish prospective fixture readiness, but do not join an AX element to physical native pixels or qualify historical marketing captures. No widget layout or production preferences are changed by the diagnostic.

Selected Duo publishing qualification uses one Asset Library writer and content-based readback of both API views. The GET-only compatibility inspector compares native-size decoded PNG pixels and records a target-specific proof; the source version’s proof cannot supply a new target’s IDs. Focused tool fixtures cover owned partial progress, read-only completed resume, stale views, foreign content and resource drift, partial rollback with surviving originals, and both-view completion before metadata writes. The public publisher’s offline dry run creates no journal or requests. Local fixture success does not establish Apple write propagation or alter historical capture evidence.

To deliberately choose a different installed runtime or device templates, set `APP_STORE_IOS_RUNTIME` to the runtime's exact identifier, version, or name and set `APP_STORE_IPHONE_DEVICE` and `APP_STORE_IPAD_DEVICE` to exact simulator names. The runner does not fall back to the latest runtime when the default iOS 27.0 runtime is unavailable. When adding a language, keep the localization catalog, project regions, `AppStoreScreenshots.xctestplan`, `.github/ci-tools/capture-app-store-screenshots.sh`, `.github/ci-tools/app-store-release-locales.json`, and this guide in sync. When adding a scene, keep `AppStoreScreenshotTests.swift` and the runner's scene arrays in sync.

### Scene-refresh

When the shipping app and fixtures are unchanged, a supported scene replacement can reuse the remaining capture evidence. Review an English pilot first, then run:

```sh
.github/ci-tools/refresh-app-store-screenshots.sh \
  --base-capture /absolute/path/to/complete-original-capture \
  --base-input-context /absolute/path/to/original-input-context.json \
  --base-input-verification /absolute/path/to/verified-original-inputs.json \
  --output /absolute/path/to/new-scene-refresh-capture
```

This command requires Python 3.9+, Xcode, the original runtime and Xcode version, and a complete original thirteen-locale, two-family capture with its aggregate XCTest result, raw attachment manifest, source PNGs, log, and recorded source context. The currently supported replacement is defined by the scene contract in `.github/ci-tools/app-store-screenshot-provenance.py`; it is not an arbitrary scene selector. `--derived-data` selects a reusable build cache; `--device-name` selects an accepted iPhone template. It creates one disposable iPhone, builds the actual test products, selects the explicitly guarded scene-refresh test in a copied generated test plan, and captures all thirteen locales. It does not prepare or alter a Home Screen widget. Failure retains the sibling `<output>.refresh-work` evidence directory and deletes only its disposable device.

The new capture has `mode: "scene-refresh"` and a hashed `screenshot-provenance.json`; it explicitly identifies both original result bundles and both iPhone destinations. Every one of its 260 source images is bound to its original device, locale, test attachment and bytes. The full base and fresh aggregate result bundles, raw attachments, source images and source contexts are copied under `origins/`; the base run is never modified. The historical refresh contract retains the former Zen scenes and refreshes one iPhone Quick Match scene per locale: exactly 247 sources must remain byte-identical, and only the thirteen declared replacements may change. The Raked Garden replacement changes both families and the iPhone source orientation, so it requires a new full capture. Arbitrary screenshot mixing is rejected. Source context records permit only the bounded screenshot test/tool and testing guide changes; shipping source changes require a new complete capture instead.

The offline verifier checks every evidence inventory and image hash and can be called by preparation and staging before their existing full matrix, decoded PNG, framing and manifest gates:

```sh
python3 .github/ci-tools/app-store-screenshot-provenance.py verify \
  --capture-root /absolute/path/to/new-scene-refresh-capture
python3 .github/ci-tools/tests/test_app_store_screenshot_provenance.py
```

Retained screenshots can retain their previous visual review only when their final framed bytes also match the reviewed hashes. Review every new localized output. The refresh never publishes metadata or screenshots.

### iPhone Duo

The Duo's ten App Store scenes come from `AppStoreScreenshotTests/testDuoAppStoreScenes`, which
skips unless a host answers it. The capture script builds once, then runs the journey once per
locale while its host presses each pose (Closed for the outer display, Open for the inner) in
Device Hub and saves the display at native size with `simctl io screenshot` (1398 × 2034 outer,
2853 × 2007 inner): XCTest's own inner-display image is a row and a column short.

```sh
.github/ci-tools/capture-duo-app-store-screenshots.sh \
  --device <Duo UDID> --output <new directory> [--locale fr-FR]... [--slots 07-messages]
```

Prepare the simulator once: boot it, show it in its own Device Hub window (the title begins with
its name), set light appearance, and give it a second Home Screen page holding only Surround's
medium correspondence widget, left as the last page; the widget scene swipes left from Home to
reach it. The terminal needs Accessibility access to press poses. The script pins the status bar
to 9:41. Each locale gets `raw/`, `capture-manifest.json` (slot, pose, display and SHA-256 of each
capture), `host-log.jsonl` and the test's result bundle. A pose that fails three times writes no
answer, so the journey times out rather than capture the wrong display; `--slots` retakes only
the named scenes. The widget scene runs before Messages, whose launch replaces the widget's game
fixture.

## App preview videos

Use [the preview recorder](.github/ci-tools/app-previews/capture/README.md) for
offline Home, Quick Match and game footage on iPhone, landscape iPad and
Open iPhone Duo. The fixture requires a Debug simulator, UI testing and explicit
preview arguments. It leaves the screenshot scene contract unchanged.

The [preview publisher](.github/ci-tools/app-previews/README.md) accepts ordered
MP4 bundles for an editable iOS version. It has its own offline validation,
read-only preparation, approval digest, journal and verification. Screenshot
and release-note publication does not include preview videos.

## Reviewed App Store Connect publishing

`.github/ci-tools/app-store-release.sh` prepares and publishes screenshots and localized listing metadata through the App Store Connect API. The implementation, locale contract, tests, and this documentation belong in the public `Surround` repository because they are coupled to the Xcode project and deterministic screenshot fixtures. Unpublished release packages belong in the private umbrella repository's `AppStoreReleases/` directory. Keep the API private key outside both repositories.

The public locale contract maps these App Store locales to screenshot test-plan configurations:

| App Store locale | Screenshot configuration |
| --- | --- |
| `en-US` | `en-US` |
| `fr-FR` | `fr-FR` |
| `de-DE` | `de-DE` |
| `ja` | `ja-JP` |
| `vi` | `vi-VN` |
| `th` | `th-TH` |
| `zh-Hans` | `zh-Hans-CN` |
| `zh-Hant` | `zh-Hant-TW` |
| `ko` | `ko-KR` |
| `es-ES` | `es-ES` |
| `es-MX` | `es-MX` |
| `pt-BR` | `pt-BR` |
| `pt-PT` | `pt-PT` |
| `ms` | `ms-MY` |
| `id` | `id-ID` |

Initialize a private package for a version from the public repository root:

```sh
.github/ci-tools/app-store-release.sh init \
  --version 2.1 \
  --output ../AppStoreReleases/2.1
```

The generated `release.json` references one `localizations/<locale>/whats-new.txt` file for each locale. Fill all fifteen release-note files. A localization may also patch version-scoped `description`, `keywords`, `promotionalText`, `supportUrl`, and `marketingUrl`, or app-wide `name`, `subtitle`, and `privacyPolicyUrl`. Long descriptions and promotional text can use `descriptionFile` and `promotionalTextFile`. The top-level optional `copyright` patches the version-wide value. Omitted fields remain unchanged; an explicit `null` clears only fields whose schema permits clearing. For a locale absent from the released source version, `prepare` requires effective non-empty values for `description`, `keywords`, `supportUrl`, `name`, `subtitle`, and `privacyPolicyUrl`; explicit release-package values take precedence, while values already present in the reviewed target draft are accepted as fallback. The localized name must contain 2–30 characters, and the privacy policy URL must be an absolute HTTP(S) URL. Validation applies Apple's field limits, including the 100-character keyword limit measured conservatively with Swift's UTF-16 view so localized combining marks count the same way as App Store Connect.

Run the offline validation before using API credentials:

```sh
.github/ci-tools/app-store-release.sh validate \
  --release ../AppStoreReleases/2.1/release.json
```

This validates the release package and checks that the shipping app, widget, notification-content extension, and notification-service extension all resolve to `MARKETING_VERSION = 2.1` in the Release configuration. It does not contact App Store Connect. Reusable Xcode and Swift build data stays under `.build`.

Create an App Store Connect API key with the minimum role needed to manage the app, store its downloaded `.p8` file outside Git, and export only its identifiers and path:

```sh
export ASC_KEY_ID='YOUR_KEY_ID'
export ASC_ISSUER_ID='YOUR_ISSUER_ID'
export ASC_PRIVATE_KEY_PATH='/absolute/private/path/AuthKey_YOUR_KEY_ID.p8'
```

Prepare the release:

```sh
.github/ci-tools/app-store-release.sh prepare \
  --release ../AppStoreReleases/2.1/release.json
```

Preparation validates locally, takes a read-only snapshot of the target listing, preflights version state and first-time-localization metadata, then captures and validates all 260 screenshots. It creates a unique gitignored `.build/AppStoreRelease-*` artifact with the source snapshot, normalized release, screenshot gallery, metadata diff, and `publish-manifest.json`. Inspect both the capture's `index.html` and the artifact's `review.html` before publishing.

For a patch release that changes only What's New and deliberately reuses every listing field and screenshot from an exact released version, use the metadata-only preparation path:

```sh
.github/ci-tools/app-store-release.sh prepare-metadata-only \
  --release ../AppStoreReleases/2.2.1/release.json \
  --source-version 2.2
```

This performs the same local release and shipping-version validation and takes a read-only App Store Connect snapshot, but it never launches screenshot capture. It requires the private release package to contain exactly `whatsNew` for all configured locales: version-wide, other version-localized, and App Info fields are rejected. It separately captures live and draft App Info and requires their localized fields, non-state attributes, categories, and age-rating declaration to match ID-free. It also verifies that the confirmed source has the exact locale/screenshot-family/count contract and that every screenshot has a file name, checksum, and `COMPLETE` processing state. The resulting artifact is named `.build/AppStoreRelease-MetadataOnly-<version>-<timestamp>` and contains the snapshot, normalized release, zero-screenshot manifest, and focused `review.html`.

After reviewing the exact source version, target version, notes, and manifest digest shown there, publish with all three confirmations:

```sh
.github/ci-tools/app-store-release.sh publish-metadata-only \
  --manifest .build/AppStoreRelease-MetadataOnly-2.2.1-<timestamp>/publish-manifest.json \
  --confirm-source-version 2.2 \
  --confirm-version 2.2.1 \
  --confirm-manifest-digest <reviewed-sha256>
```

The metadata-only publisher may create the confirmed target version. It omits `releaseType` from that POST, waits for Apple's inheritance to settle, and compares the target with the source by locale, non-What's-New metadata, screenshot family, order, file name, checksum, and processing state. Resource IDs are excluded from the inheritance comparison because copied resources receive new IDs. After that gate, the only permitted writes are sparse version-localization PATCHes whose attributes contain exactly `whatsNew`. It has no screenshot, preview, App Info, build, submission, or DELETE write route. Mutations are single-attempt, and a stable bundle/platform/version advisory lock prevents distinct handoffs from racing. Its `metadata-only-publish-journal.json`, post-create snapshot, and final snapshot support bounded reconciliation; an ambiguous target-version POST is never replayed automatically.

When the version already exists (for example after the metadata-only publisher created it, or by
hand in App Store Connect) and the new screenshots are already framed, publish only what changed:

```sh
.github/ci-tools/app-store-release.sh prepare-delta \
  --release ../AppStoreReleases/3.0.1/release.json \
  --screenshots-root <framed screenshots>
.github/ci-tools/app-store-release.sh publish-delta \
  --plan .build/AppStoreRelease-Delta-3.0.1-<timestamp>/delta-plan.json \
  --confirm-version 3.0.1 --confirm-plan-sha256 <reviewed-sha256> --locales en-US
.github/ci-tools/app-store-release.sh publish-delta \
  --plan .build/AppStoreRelease-Delta-3.0.1-<timestamp>/delta-plan.json \
  --confirm-version 3.0.1 --confirm-plan-sha256 <reviewed-sha256>
```

`prepare-delta` changes nothing: it snapshots the version, reads Duo placements when the root has
`iphone-duo-profile` folders, and plans only the slots whose file differs from Apple's checksum and
the What's New fields that differ. `publish-delta --dry-run` repeats the plan's checks offline, and
`verify-delta --plan` checks the live version against it. See the tool's README for the order of
writes, the journal and resumption.

Publishing is deliberately a separate, explicit command:

```sh
.github/ci-tools/app-store-release.sh publish \
  --manifest .build/AppStoreRelease-2.1-<timestamp>/publish-manifest.json \
  --confirm-version 2.1
```

Only the two explicit publishing commands mutate App Store Connect. The full `publish` path verifies the exact version, manifest checksums, and unchanged remote snapshot; uploads and orders exactly ten iPhone and ten iPad screenshots per locale; applies only reviewed metadata; and reads the result back. Its sibling `publish-journal.json` supports a reconciled rerun after a journaled interruption; an ambiguous create or upload-reservation outcome stops for inspection instead of being replayed blindly. Neither workflow uploads or selects an app build or submits the version for App Review.

Validate the public wrapper and tool without production requests:

```sh
bash -n .github/ci-tools/app-store-release.sh
swift test \
  --package-path .github/ci-tools/AppStoreConnectTool \
  --scratch-path .build/AppStoreConnectToolTests
```

Tool tests use mocked HTTP responses. Never supply production credentials to an automated test process.

## Game Detail design fixtures

The manual Game Detail artboard suites opt in with `TEST_RUNNER_SURROUND_ARTBOARD_AUDIT=1`. Their compatibility-mode launches use `--surround-game-detail-design-artboard <1...91>` to select matching players, turns, board positions, clocks, chat, teams, and scoring data. These fixtures use the ordinary Home-to-game navigation route so native navigation controls appear in the captures. The design flag requires both offline UI-testing and compatibility-screenshot mode; App Store screenshot launches reject it and retain their original fixture contract.

`--surround-ui-theme rakedGarden` selects the Raked Garden theme in the isolated offline preferences suite; `nebulaPearl` selects Nebula & Pearl, `surroundStudio` selects Surround Studio, and `frostPine` and `feltMeadow` select Frost & Pine and Felt Meadow, which are sold: the theme a run starts in counts as owned. Release builds offer Classic, Studio, Garden, Nebula, Flowing Ink and the three paid themes; a stored Debug-only theme falls back to Classic there. Garden, Studio and Meadow follow the device appearance; Nebula remains dark. Pass `--surround-ui-appearance light` or `--surround-ui-appearance dark` for deterministic adaptive-theme fixtures, or omit it to test live device-appearance changes. Their daytime phone and iPad audits explicitly select light appearance. Focused theme audits keep the same artboard fixtures and Home-to-game route:

- `GameDetailIPadArtboardAuditTests/testRakedGardenThemeOrientations` captures Play through native landscape/portrait rotation and Home after Back; `testRakedGardenThemePanels` captures Chat, Analyze and Zen in both orientations.
- `ArtboardPhoneAuditTests/testRakedGardenThemeStates` captures Play, Chat, Analyze and Zen in both full-size phone orientations; `testRakedGardenThemeScoring` captures stone removal and score details. Run `testRakedGardenThemeSmallPhone` on an SE-size simulator for the smaller Play, Analyze and scoring fixtures.
- `GameDetailDuoArtboardAuditTests/testRakedGardenThemeStates` checks the pose selected with `TEST_RUNNER_SURROUND_DUO_POSE=closed-portrait|closed-landscape|book-wide|open-wide|book-tall`. Set the physical Simulator pose first. The test uses the existing geometry and selected-branch assertions and does not change the fold pose; verify the active-display host captures for Book/Open.

Each Raked Garden audit above also has `testSurroundStudioTheme…` and `testFeltMeadowTheme…` counterparts that reuse the same geometry and continuity checks. Theme attachments have a `raked-garden`, `surround-studio` or `felt-meadow` suffix so visual review can distinguish them from standard-theme artboards. A passing geometry audit still requires visual inspection of textures, controls, stones, small board marks and score overlays.

On iPhone and iPad, people choose the theme in Settings › Appearance, a game's Options sheet, or Home's Appearance popover, which also holds the Compact/Large display mode. Settings also chooses where it applies: Whole app (the default), where Home, Settings, Public games and Game history wear it as well, or Games only, where they stay Classic. On the whole app a dark-only theme such as Nebula & Pearl also holds the window dark, so screens that do not wear themes yet, sheets and bars turn dark too. `ThemedScreensUITests` captures Public games and Game history in Raked Garden, Nebula & Pearl and Classic for review, and measures Messages dark with Nebula & Pearl on the whole app and light with Games only; it sets the Simulator to Light Mode and restores it. Add `--surround-ui-theme-games-only` to start on Games only. In those three places the picker is one row that scrolls sideways (`ThemeStrip`): the themes the person can use, then the locked ones, with a link to All themes, which holds the full list as a grid. `ThemePickerUITests` covers the three pickers, Debug-only themes and the scope choice on the compact iPhone layout. Its `testSettingsKeepsItsPlaceAsAThemeComesAndGoes`, on iPhone and iPad from iOS 26, chooses Surround Studio in Settings and then Classic again, at the usual and at a large text size, and checks that the tiles and the bar's height stay as they were. Of these systems only iOS 27 leaves a page too high afterwards, so on CI's iPads with iPadOS 26 it guards the title's height alone: run it on iOS 27 too after changing a scene's title. Each tile's preview square is hidden from VoiceOver but carries a `theme.preview.<theme>` identifier, which XCTest still lists; the tests check that every preview fills its tile, so a host shorter than its options must scroll them rather than squeeze some tiles more than others. Every tile of the row stays mounted, so the tests find all of them; `revealed` drags the row toward a tile that sits off its side before tapping it. `--surround-ui-appearance-popover-height 200` (Debug offline launches only) caps Home's Appearance popover; the row is one tile high, so only a very short popover is too short, and `testHomeAppearanceKeepsTileSizeInShortPopover` checks that the tiles keep their size there. Tiles grow with the text size and fewer show; in All themes the grid uses three columns at xxLarge text and above, and two at accessibility sizes. The iPad case opens the popover in landscape, at xxxLarge and accessibility text sizes, and in portrait. The popover hangs from the Appearance button itself. On iOS 26 and later it grows from the button without an arrow; earlier systems point an arrow at it. Every opening checks that it sits across from the button and starts between 20 pt above the button's top and 12 pt below its bottom, which a popover hanging below the large title fails, and that the bar shows Appearance and no More menu. The popover depends on that: a bar that folded Appearance into a More menu would open it at the top left. Home's bar holds only the account menu and Appearance, and `testHomeBarNeverFoldsAppearance` checks that it shows the button and no More menu: at the largest text size, right to left, at the top of Home and, where it has more than fits, scrolled, and on iPad in both orientations and in the native 375 × 548 window. Run it with `TEST_RUNNER_SURROUND_UI_LANGUAGE` set to a long language such as `de` after changing Home's bar or tab labels. Keep other actions out of Home's bar. The iPhone and iPad landscape cases reopen the popover after visiting a game and coming Back, and the iPad case turns to portrait and back while the app runs, and once more with the popover open. It first restores a full-size window if an earlier run left one resized.

The pickers show thumbnails from `Assets.xcassets/ThemePreviews`, rendered from the app's own `ThemeLivePreview`, so opening one never decodes every theme's full-size art. After changing a theme's scene, board or stones, or adding a theme, regenerate them: launch a Debug build on an iOS Simulator with `--surround-ui-testing --surround-theme-preview-export`, wait for `Documents/ThemePreviews/done` in the app's data container, then run `.github/ci-tools/update-theme-previews.py` with that folder. A theme without a thumbnail falls back to the live preview, and `SurroundThemeTests/testEveryThemeHasPickerThumbnails` fails until it has one. After changing the script, run `python3 .github/ci-tools/tests/test_update_theme_previews.py`.

Debug-only themes keep their art and thumbnails in `Surround/DebugThemes.xcassets`, which the Release and Beta Release configurations exclude, so shipping builds carry only the released themes' art. Debug builds and `SurroundTests` compile both catalogs. The script puts a Debug-only theme's thumbnail there, following the `themes.json` the export writes. To release a theme, add it to `SurroundTheme.released` and move its art folder, its stone sounds and its thumbnail imageset into `Assets.xcassets`; `SurroundThemeTests/testOnlyReleasedThemesShipTheirArt` fails while any theme's art is in the wrong catalog.

Flowing Ink is a free family with one picker tile and four stored mode IDs: `flowingInk` (monochrome with background), `flowingInkJade` (color with background), `flowingInkJadePlain` (color without background), and `flowingInkPlain` (monochrome without background). The Game Detail `paintbrush.pointed` button appears only while Flowing Ink is selected and animates the cycle in that order (without animation when Reduce Motion is enabled). Choosing the picker tile from another theme enters at `flowingInk`. The modes follow the selected system/app appearance. Light uses white boards for monochrome, pale jade with the color landscape, and wooden yellow for color without background. The wooden mode also uses warm paper, brown controls and matching panels. Dark uses charcoal landscapes and subdued gray, jade or warm wood boards, with coordinated surfaces. Stones, clocks, player chips and action controls retain flat fills. Each mode accepts `--surround-ui-theme`; `--surround-ui-appearance light|dark` explicitly overrides the fixture appearance. `ThemePickerUITests/testFlowingInkToolbarCyclesAndRetainsTheSelectedVariant` checks family-only toolbar visibility, cycling and navigation continuity. For a short host-recorded transition clip, set `TEST_RUNNER_SURROUND_FLOWING_INK_TRANSITION_RECORDING=1` and record between its `[RecordStart] flowing-ink-cycle` and `[RecordStop] flowing-ink-cycle` markers. `ArtboardPhoneAuditTests/testFlowingInkThemeStates` captures Light Play, Chat, Analyze and Zen in both orientations; `testFlowingInkNightThemeStates` repeats them in jade using the device's Dark appearance, without a fixture override, and restores the device afterward. The phone `testFlowingInkControlStates` and `testFlowingInkJadeControlStates` selectors, plus their `Night` counterparts, capture urgent, disconnected, undo, agreement, estimated-score and header clocks and scoring details in both palettes. `testFlowingInkBoardMarkerGallery` and `testFlowingInkJadeNightBoardMarkerGallery` capture the four core/interaction panels at 20, 13 and 7 pt. Use the native marker export below with all four stored IDs to cover both plain and artwork variants at both display scales. Plain modes keep the app-wide card surfaces; only the painting is hidden. `ThemePickerUITests/testFlowingInkPlainModesKeepTheWholeAppTheme` checks both plain modes in Light/Dark through Home, History, Public and Settings.

`GameDetailIPadArtboardAuditTests/testFlowingInkJadeThemeOrientations` and `testFlowingInkJadeThemePanels` cover Light iPad layouts; `testFlowingInkNightThemeOrientations` and `testFlowingInkNightThemePanels` cover Dark monochrome. Run `testFlowingInkThemeNarrowWindow` (375 × 548) and `testFlowingInkThemeTallWindow` (375 × 1000) separately; both restore the native full-size window afterward. `testFlowingInkDarkHomeIconSurfaces` checks that the conditional-move control is visible and hittable in both Dark palettes, then captures its icon on the white clock surface for contrast review. `GameDetailDuoArtboardAuditTests/testFlowingInkThemeStates` and `testFlowingInkJadeNightThemeStates` use the same operator-selected physical pose contract as the other Duo audits. `testFlowingInkPhysicalFoldRetainsAnalysis` starts in Closed portrait, steps back from the fixture seed to a nondefault variation, then the host selects Open, Partially Open and Closed on its `[FlowingInkFoldReady]` markers without relaunching. It checks the exact retained variation and working Previous → Next after each physical transition. This focused journey does not claim a twelve-pose/rotation sweep. Artwork uses uniformly scaled corner plates, so review the waterfall and pine on phone portrait/landscape, a square picker tile, narrow iPad windows and Duo poses. The theme tests check all modes' small-board contrast, plain-mode surface semantics, adaptive surface readability, native flat stones and the actual clock outline at header/compact/full sizes and 2×/3×, an explicit Light override inside a dark environment, and scene proportions/landmark retention. For the native Increase Contrast check, record the current `simctl ui <device> increase_contrast` value, enable it for representative ordinary/header/score clocks, then restore the original value. The single family preview includes Light and Dark thumbnails.

With Whole app, Home wears the same theme as Game Detail. For a visual check of Home's rows, add `--surround-home-states` to a plain offline launch (`--surround-ui-testing`, without compatibility mode). It adds games on low time, paused for the weekend, in stone removal, without an OGS speed tag, and with an unknown clock system, one of them awaiting the user's acceptance of stone removal. `--surround-home-finished-only` shows Home with no active games and one finished game. On iPhone and iPad, compare Compact and Large display modes, with and without a theme. At 120 pt, boards draw the theme’s flat colors. Large tiles keep boards at 266 pt or more, so they draw detailed stones and theme art. On Mac, compare Boards and List in the Home toolbar. Live boards stay at 120 pt in both modes. Correspondence boards measure 120 pt in List and at least 266 pt in Boards. Resize the window until a new column appears and check that 19×19 boards still show detailed stones.

In a plain offline launch, game 26268404 is a live game on the user's move with the 30 minutes of its Fischer clock from the launch second, standing still there: its bundled clock, last moved in 2020, would read 0:00, low on time. The live-game banner fixture's ticking clocks (`--surround-fixture-clock-ticks`) and the Activity states time it again. In every UI-testing launch the time a search or one of the user's own challenges has waited stands still at the launch second too, as search spinners do (`SearchSpinner`), so no screen redraws each second for it; only an Activity state with `--surround-activity-clock running` keeps it moving.

For Activity and notices work, add `--surround-activity-state <state>` to a plain offline launch (`--surround-ui-testing`, without compatibility or App Store mode). Game 26268404 stays the user's own game. Around it, the launch shows one fixed set of games, challenges, searches and conversations: `nothing-waiting`, `live-your-move`, `live-their-move`, `low-time`, `low-time-crossing`, `stone-removal`, `game-started`, `game-started-correspondence`, `challenge-received`, `unusual-challenge`, `searching`, `waiting`, `hosting-rengo`, `correspondence-your-move`, `nothing-leads`, `several`, `superchat`, `rematch-offered`, `rematch-both-asked` or `unusual-rematch`. Every time is a fixed offset from the launch second, and nothing ticks. `--surround-activity-clock running` lets time pass from there, and `--surround-fixture-clock-ticks` then moves the clocks too. `low-time-crossing` leaves the user 0:12 in the last period of a live game, so their clock falls below 10 seconds 2 s after launch; it needs both flags, and the app stops at launch without them. In `stone-removal` the opponent has accepted a removal of no stones and the user hasn't, so the game offers Accept. `game-started-correspondence` is `game-started` with game 26268404 a correspondence game. `hosting-rengo` gives an organizer outside both teams one player on each team and a third waiting for assignment. Launch with `--surround-activity-open sheet` and select the waiting row to open the Rengo card. With `--surround-activity-actions succeed`, assigning the third player enables Start. Unassigning them disables it again. With `fail-once`, the roster stays unchanged on the first request. Captures and the App Review presentation ignore the state. The app stops at launch if the state is combined with a flag that rewrites the same data (Home states, finished-only, the live-game banner and widget routing journeys, or the Messages content flags), or with `--surround-fixture-clock-ticks` on a frozen clock. `ActivityFixturesTests` lists what each state shows.

`--surround-activity-open sheet` (Debug) opens the Activity list once at launch, as a sheet over the offline root, on iPad too; `game-popover` opens game 26268404 and then its in-game control's popover, which Game Detail presents from the control. `--surround-activity-actions succeed` (Debug) makes the offline service answer Accept, Reject, Withdraw and Rengo team assignments itself after 0.35 s. An accepted challenge starts an active game whose id is the challenge's plus 900000, live or correspondence as the challenge is, and a rejected or withdrawn challenge leaves its list. With `fail-once`, each challenge's first action fails and later ones succeed. `succeed-listed` answers as `succeed` does, but leaves each challenge in the service's lists, as OGS does until its next update, so only the app's own hiding takes it off the bar and the list. A Quick Match withdraw still goes to the offline socket, which never confirms it, so it fails after 8 s. Both flags need an Activity state, and the app stops at launch without one or with a malformed value. `ActivityListUITests` holds the list's journeys: each opener, the rows' actions and their results in place, offline dimming, and popovers that stay when their opener goes. At regular width every real opener shows a popover, so the journeys find the list by `activity.list` and check the style only where it is the point; the Searching card's popover journey runs on iPad only. `ActivityConversationUITests` holds the journeys that open Activity's conversations from the bar's "3 waiting", or the Now section's row, a draft typed in the list that Messages keeps, friend request results that keep their place in Messages' inbox until it goes off screen, and two of a conversation's own: the control that shows the live game that needs you, as the chip or as the icon with its badge, and the conversation going offline with its window, Send dimmed and its status line shown or hidden beside the root's. On iOS that journey drops the window's connection with the connection command below only once the conversation shows, so its 30 s of Reconnecting… start there however long the launch took. Those two have Mac branches, which run signed and under Automation Mode in Messages' pane, launched offline. The simulator has no VoiceOver, so neither class checks where focus moves. CI runs both classes in the `activity` phase, a step of its own in each Messages job. Together they take about seven and a half minutes on a local iPadOS 26 simulator, and hosted runners take up to twice as long: on December 28 and 29, before three of their 19 journeys were added, the Activity step took 10 to 15 of its 30 minutes on iPadOS 26 and 8 to 10 on 18; in seven runs of November 5–10, iPadOS 26 `messages-2` already took 33–45 minutes of its 46, and on November 9–10 the composer step took 19–27 of its 41, before the moderator cover's journeys joined it.

`--surround-activity-state superchat` starts covered by the moderator cover in every window. The state starts WardenKestrel's superchat once per launch, so a window opened after Done stays uncovered. With an Activity state, `--surround-activity-connection offline` starts its socket down (`.reconnecting`); `online` is the default. `--surround-signed-out-offline` (Debug) starts a plain offline launch signed out, with every window's socket down the same way, for root screens with no account and no connection: the public games stay, the user's games, challenges and conversations go, and the connection commands below bring the socket back. The app stops at launch if it is combined with a capture, the App Review presentation or an Activity state. In every offline run except captures and the App Review presentation, with or without an Activity state, Debug commands stand in for OGS, and every window's service hears each one. Post them with `xcrun simctl spawn <device> notifyutil -p com.honganhkhoa.Surround.debug.superchat.<command>`, from a UI test through the Darwin notify center, or from the Superchat (Debug) menu on the Mac and in the iPadOS menu bar, whose disabled Covered or Not covered line reads the app's superchat store. The commands are `start` and `end` for WardenKestrel; `start-second` and `end-second` for SentinelHeron, a second moderator with no profile or history; `echo`, the moderator's own copy, which never covers; and `reconnect`, after which every window's socket authenticates again and OGS confirms it without a re-send, so the cover lifts once the 10 s re-send window passes. Two connection commands, `com.honganhkhoa.Surround.debug.connection.drop` and `com.honganhkhoa.Surround.debug.connection.restore`, are posted the same way: every window's socket goes to `.reconnecting`, as when the connection is lost, which freezes its games' clocks, and back; each logs `CONNECTION-DEBUG <name> services=<count>`. A third, `com.honganhkhoa.Surround.debug.connection.pass-unreachable-delay`, belongs to `--surround-connection-outage-held` (Debug). With that option a window of the offline root waits an hour, not 30 seconds, before it says Can’t reach OGS, so an outage says Reconnecting… however long a journey's launch and its steps take, and the command passes the wait at once in every window. An outage that begins afterwards, by a Retry too, is held again; the 2-second rules keep real time; without the option the command does nothing. `SurroundJourneyUITestCase.launchApp` holds the timeout on both iOS and Mac so a slow XCTest launch cannot skip Reconnecting. Once the first status is visible, call `passUnreachableDelay(in: app)` to check Can’t reach OGS and Retry. On iOS this posts `.passUnreachableDelay`. A signed Mac test uses the offline Superchat (Debug) menu’s Advance Connection Timeout command (⌃⌥⌘U). `ConnectionStatusModelTests` checks the 30-second rule itself, and the held clock. For a device or the Mac, where `notifyutil` may not reach the app, `--surround-superchat-debug-script start@0,end@30,…` runs the commands at those seconds after launch; a malformed script stops the launch. Each command logs a `SUPERCHAT-DEBUG` line, and the cover's window logs lines that start with `NOTICES-COVER`, under subsystem `com.honganhkhoa.Surround`, categories `SuperchatDebug` and `NoticesCover`. XCTest still lists the elements under the cover, so UI tests assert that they aren't hittable. `SuperchatCoverUITests` holds the cover's journeys; on the Mac, those that post commands, turn the device or open links skip. Its link journeys hand a link to the running app with `XCUIDevice.shared.system.open`: `XCUIApplication.open` terminates the app and launches it again with the link, so the link would reach a fresh process. Its seven presentation journeys raise the cover over a sheet, a popover, an alert, a confirmation dialog, a context menu, the share sheet and a Safari view, and run only with `TEST_RUNNER_SURROUND_UI_SUPERCHAT_PRESENTATIONS=1`, because the share sheet and the Safari view are system UI that hosted simulators may draw differently. `testLargestTextLandscapeFits` launches offline at the largest text size and measures the cover by frames in landscape and portrait: the header with Reconnecting… under its title, and the end card with Done under its line. After changing the cover's wording, run that journey alone with `TEST_RUNNER_SURROUND_UI_LANGUAGE` set to a long language such as `fr`; the class's other journeys check English text. With `TEST_RUNNER_SURROUND_UI_SUPERCHAT_MIDWAY=1`, `testOwnGameNavigationAndSwitchingRemainResponsive` raises the cover over the open game after half its cycles, checks that the board underneath isn't hittable, ends the superchat, taps Done and finishes the remaining cycles; without it the journey is unchanged.

`ActivityConversationUITests/testTheSidebarComesBackAfterALinksGameOverATypedReply` types a reply beside an iPad's open sidebar, follows a link to a game, and checks that Back brings the sidebar back. On iPadOS 27.2 the window's SwiftUI host took the keyboard's height from the tab container for a moment as the keyboard left. The app noted that size as the one with the sidebar beside content, and the sidebar stayed closed after the game. A page that comes together with its tab would also slide in squeezed to that height, which no test sees. The host now tracks no keyboard (`IPadTabBarController`), so the container keeps its height. In trials on iPadOS 18.6 and 26.5 it kept its height without that, so there the journey says little about it, and CI doesn't run iPadOS 27. There it needs a docked software keyboard and fails without one: detach the simulator's hardware keyboard first, as the `activity-bar` phase does.

`ActivityConversationUITests/testAllMessagesShowsTheInboxInAWindowThatBecameNarrow` shows Messages in a wide window, with a conversation beside the inbox, makes the window narrow behind Home (it turns an iPhone upright, or resizes the window of an iPad with iPadOS 26 or later) and chooses All messages. Messages hears of the narrow window only as its tab is shown, just before its stack is on screen, and must not bring the conversation over the inbox then. A window that becomes narrow with Messages in front still does, which the journey checks last. `NavigationTwinTests` replays both without views, and checks that a Messages tab chosen by hand still brings the conversation.

`--surround-activity-state superchat` starts covered by the moderator cover in every window. The state starts WardenKestrel's superchat once per launch, so a window opened after Done stays uncovered. With an Activity state, `--surround-activity-connection offline` starts its socket down (`.reconnecting`); `online` is the default. `--surround-signed-out-offline` (Debug) starts a plain offline launch signed out, with every window's socket down the same way, for root screens with no account and no connection: the public games stay, the user's games, challenges and conversations go, and the connection commands below bring the socket back. The app stops at launch if it is combined with a capture, the App Review presentation or an Activity state. In every offline run except captures and the App Review presentation, with or without an Activity state, Debug commands stand in for OGS, and every window's service hears each one. Post them with `xcrun simctl spawn <device> notifyutil -p com.honganhkhoa.Surround.debug.superchat.<command>`, from a UI test through the Darwin notify center, or from the Superchat (Debug) menu on the Mac and in the iPadOS menu bar, whose disabled Covered or Not covered line reads the app's superchat store. The commands are `start` and `end` for WardenKestrel; `start-second` and `end-second` for SentinelHeron, a second moderator with no profile or history; `echo`, the moderator's own copy, which never covers; and `reconnect`, after which every window's socket authenticates again and OGS confirms it without a re-send, so the cover lifts once the 10 s re-send window passes. Two connection commands, `com.honganhkhoa.Surround.debug.connection.drop` and `com.honganhkhoa.Surround.debug.connection.restore`, are posted the same way: every window's socket goes to `.reconnecting`, as when the connection is lost, which freezes its games' clocks, and back; each logs `CONNECTION-DEBUG <name> services=<count>`. A third, `com.honganhkhoa.Surround.debug.connection.pass-unreachable-delay`, belongs to `--surround-connection-outage-held` (Debug). With that option a window of the offline root waits an hour, not 30 seconds, before it says Can’t reach OGS, so an outage says Reconnecting… however long a journey's launch and its steps take, and the command passes the wait at once in every window. An outage that begins afterwards, by a Retry too, is held again; the 2-second rules keep real time; without the option the command does nothing. A fourth, `com.honganhkhoa.Surround.debug.connection.answer-player-searches`, belongs to `--surround-messages-loading`, whose journeys launch as captures do and still hear it: every held player search answers, as with the Search button in that fixture's row at the window's bottom, which a docked keyboard covers. A fifth, `com.honganhkhoa.Surround.debug.connection.answer-game-fetches`, belongs to `--surround-held-game-fetches` (see “Game pages that load” below). Every iOS journey launches with the outage option (`SurroundJourneyUITestCase.launchApp`), so a journey that needs Can’t reach OGS posts the command with `post(.passUnreachableDelay)` once its outage shows, and none waits the 30 seconds out. The Mac's journeys cannot post, so they launch without the option and wait: there an outage keeps real time. A journey that runs on both reads `launchHoldsConnectionOutage`: where the launch holds nothing it allows either wording once its steps could have taken the 30 seconds, and waits them out where it needs Can’t reach OGS, as `ActivityListUITests.testOfflineDimsActionsButViewAndOpenWork` does. `ConnectionStatusModelTests` checks the 30-second rule itself, and the held clock. For a device or the Mac, where `notifyutil` may not reach the app, `--surround-superchat-debug-script start@0,end@30,…` runs the commands at those seconds after launch; a malformed script stops the launch. Each command logs a `SUPERCHAT-DEBUG` line, and the cover's window logs lines that start with `NOTICES-COVER`, under subsystem `com.honganhkhoa.Surround`, categories `SuperchatDebug` and `NoticesCover`. XCTest still lists the elements under the cover, so UI tests assert that they aren't hittable. `SuperchatCoverUITests` holds the cover's journeys; on the Mac, those that post commands, turn the device or open links skip. Its link journeys hand a link to the running app with `XCUIDevice.shared.system.open`: `XCUIApplication.open` terminates the app and launches it again with the link, so the link would reach a fresh process. Its seven presentation journeys raise the cover over a sheet, a popover, an alert, a confirmation dialog, a context menu, the share sheet and a Safari view, and run only with `TEST_RUNNER_SURROUND_UI_SUPERCHAT_PRESENTATIONS=1`, because the share sheet and the Safari view are system UI that hosted simulators may draw differently. `testLargestTextLandscapeFits` launches offline at the largest text size and measures the cover by frames in landscape and portrait: the header with Reconnecting… under its title, and the end card with Done under its line. After changing the cover's wording, run that journey alone with `TEST_RUNNER_SURROUND_UI_LANGUAGE` set to a long language such as `fr`; the class's other journeys check English text. With `TEST_RUNNER_SURROUND_UI_SUPERCHAT_MIDWAY=1`, `testOwnGameNavigationAndSwitchingRemainResponsive` raises the cover over the open game after half its cycles, checks that the board underneath isn't hittable, ends the superchat, taps Done and finishes the remaining cycles; without it the journey is unchanged.

The in-game control's journeys use the live-game banner fixture (`--surround-live-game-banner-navigation`), in which game 26268404 is a live game on your move, so Home's correspondence games 26268398 and 26268399 show it as the control's chip, with its opponent and clock, and finished game 26268397 is in Game history. With the fixture, `--surround-fixture-clock-ticks` also gives both players of 26268404 30 minutes before the clocks tick. `--surround-game-control-cycle` (see the own-game freeze regression) and `--surround-live-game-banner-conditional-moves` need the fixture in a UI-testing launch, and the app stops at launch without it or with a malformed value. The conditional-moves flag adds the capture fixture's game 62050416, a correspondence game on the opponent's move with three conditional branches, so its bar has the chip beside three modes. In `SurroundJourneyUITestCase`, `openGameControlPopover(in:)` opens the control's popover as a person does: with `holdGameControl(_:)`, a one-second press at the control's centre that doesn't wait for the control to be hittable, since iOS 27 can leave the hidden tab bar's frame over a bottom-bar item; with a click on the Mac's native item; or with the control's item in the bar's More menu. A hold that opens nothing is tried once more, and each retry is kept as an attachment named "Game control hold retried", so a run's retries can be counted. A hold that changed the game on screen isn't tried again: it fails the journey. `windowFrame(in:)` is the app's window where the screen has it, the space every element's frame is in: in a resized iPad window the application element keeps the window's size at the screen's origin, so checks that something is on screen measure the window. `launchApp(…, language:)` gives a journey its own language, such as `fr`, in place of English or `SURROUND_UI_LANGUAGE`'s. `bottomChromeTop(over:in:)` is the top edge of the bottom chrome over a target's column, from one snapshot: a tab bar in the window's bottom half, the Activity bar (`activity.bar`) or a docked keyboard. Viewports, scrolls into view and a popover's dismissing tap stop above it, and keep a fixed margin from the window's bottom edge only where it finds none. `selectMainNavigation` first expands a tab bar that minimized on scroll, which XCTest then lists as the selected tab's one collapsed button. Home's searches for a row not yet in the tree turn the other way after three drags that didn't find it (`HomeRowSearch`), since a bar's shorter viewport can leave a row just past the edge searched from. On iPhones that use SwiftUI's tab view, before the iOS 27 container, Activity's bar shows above the tab bar on root screens and on pushed screens that aren't games or conversations: in SwiftUI's bottom accessory from iOS 26.1, and before that as a custom bar that each of those screens draws. After a game or a conversation either waits for the tab bar, which comes back once that screen has gone. On iOS 27 iPhones and the Duo, whose UIKit tab container hosts it, it shows in UIKit's bottom accessory on root screens: it clears before the tab bar hides for a game and comes back after the tab bar shows again, and from iOS 27.0 the tab bar minimizes as Home scrolls down, with the bar inline beside it. On the Duo, and a Max in landscape, a docked software keyboard clears it; on the Duo the drawer does too, from a moment after it starts to open until half a second after it closes. The closed Duo shows it on one line with the opponent's name. On iPad it floats at the content's bottom while the sidebar is hidden, and above the bottom tab bar in a compact window: from iPadOS 26 in UIKit's bottom accessory, which clears as soon as a tab's stack is asked for a game, before the game's first layout, goes as the sidebar starts to show, inside the sidebar's own animation, and comes back once the sidebar's hide completes; on iPadOS 18 as the custom bar, centred and at most 400 pt wide, which after a game or a conversation waits, in every tab, until the tab bar is back. On iPadOS 18, in a window with a sidebar, shown or hidden, the tab bar and the sidebar come back as the slide away from that screen starts; in a narrow window, and from iPadOS 26 on in every window, once that screen has gone. On iPadOS 18 the open sidebar's own button stands where Back was, so a closing within a second after the sidebar starts to come back is undone. In UI tests it is four seconds, since a slow simulator can handle a tap long after it was made. `testIPadLandscapeSidebarChoiceSurvivesGames` checks that there with six, seven and eight taps on Back in one call. Without that rule, on a simulator of an 11-inch iPad with iPadOS 18.6, six and eight taps each left the sidebar closed in 6 of 7 tries, and seven taps in none of 5, as a second tap on the button opens the sidebar again. The test can't tell a closing that was undone from taps that missed the button, so on a machine that plays the taps at another pace a pass can prove nothing. No test checks the one second itself. To check it by hand, without `--surround-ui-testing`, hold an iPad with iPadOS 18 sideways with the sidebar open, open a game from Home, tap Back, and tap the same place again about half a second later: the sidebar stays, also after the next game. From about 1.2 s after Back on, the second tap closes it, as it should. A docked software keyboard over the iPad's window clears it; one docked below a small window leaves it. The sidebar holds the Now section in its bottom bar, on iPad and on the Mac (`activity.now`): “Now”, up to two rows (`activity.now.row.<item id>`, each action `activity.now.row.<item id>.action`), one where an iPad window is too short for two below the sidebar's tab rows and none where it is too short for one, and All activity (`activity.now.all`), which opens Activity as a popover that closes as the iPad's sidebar hides. The window two rows or one need grows with the text size and with the language iOS sets the lines in, the first preferred one, even where the app shows English: Vietnamese and Arabic lines are taller, Thai and Hindi ones taller still, and Khmer and Burmese ones tallest. At accessibility sizes the tab titles wrap, so there the section lists one row at most, in a tall window, and from AX4 none. It draws nothing while nothing waits, and over a game it leaves that game out. A row keeps at least the first ten characters of its line one: the hourglass, the tile and the rank give way first, and an action whose words would still leave less is drawn as its symbol, with the words as its tooltip on the Mac and in the Large Content Viewer. The status row's words read whole, wrapping as they need; only the Mac's narrow row grows for a third line. Where the bar says all of the window's status, the custom bar and the iPad's floating bar, its status words and a lead's “Reconnecting…” badge read whole too, the hourglass, the tile and +N giving way first. On the Mac, XCTest finds the rows and All activity by their identifiers, never the section's own, and View > Activity (⇧⌘A) opens Activity in the window in front as All activity does, or as a sheet while no section shows; it is off while the window in front is signed out. `ActivityBarUITests` checks both, and the first row's status with its Retry, in four Mac journeys, signed and under Automation Mode; on iPhone and iPad they don't exist. In plain journeys the bar leads with game 26268404, so a tap that lands on it opens that game. In Debug a hidden `activity.bar.state` element beside a drawn bar names what its host drew: the kind, the lead's item id, the host and the form, such as `live game-26268404 customBar expanded`; in UIKit's accessory it says what the container applied, so an accessory UIKit still holds names itself.

Root screens say the window's connection status where each platform keeps it, in the words of the window's one source, which the window's bar state publishes, so no root shows two statuses. On iPhones and the Duo from iOS 26 it is the line under each tab's root title, the navigation item's subtitle text, which takes no identifier, so journeys read it as the navigation bar's static text: empty while connected, the words during an outage, then a space after Connected until the root leaves the screen with a push or a tab switch. Home, Public games and Settings draw the same line under their own large title with a scene-art theme. There the bar adds Can’t reach OGS with Retry, with nothing waiting too. As the words turn to Can’t reach OGS, the line can trail the bar by one read, about 0.3 seconds, so for that read the two disagree; the journeys allow it, waiting until every part of the carrier says the words. The custom bar before iOS 26 and the iPad's floating bar say every status kind, Reconnecting…, Can’t reach OGS with Retry, and Connected for 2 seconds, and a lead's second line says Reconnecting… instead. On iPad with the sidebar shown, and on the Mac on every screen but a game, the Now section's first row says it, alone where nothing waits, as signed out. The bar's status kinds and the Now section's status row are `root.connectionStatus`, and their Retry `root.connectionStatus.retry`. Before a window's first connection every carrier says Connecting… while the socket is on its first attempt, Reconnecting… once an attempt has failed, and no Connected follows; `--surround-activity-connection offline` and `--surround-signed-out-offline` start the socket `.reconnecting`, so their words are Reconnecting…. Activity's lists and Messages' conversations read the window's source; a conversation's line above its composer hides beside Messages' title line or the Now section's status row, which say the status, but for Can’t reach OGS beside Messages' title line, which has no Retry. VoiceOver hears connection changes from every screen, the Mac's included, once per app from the window in front, and before a window's first connection only Can’t reach OGS, as it first shows. It also hears Game started with a name, or Challenge from a name, as a started game or a live challenge first leads a root screen's bar or Now section, once per game or challenge.

`ActivityBarUITests` holds the Activity bar's journeys, 25 in all, on the Activity states above. Each pins its orientation, and on an iPad its sidebar, says what it expects on each host, and checks the host the bar's Debug element names: the bar leading with a live game and opening it, the same lead on every tab, "3 waiting" opening Activity, a started game, a challenge's View, Withdraw and its result, a Reject in the list, no bar over a conversation, a link's game in a tab that the window hasn't shown before, the bar under a sheet and under a docked keyboard, status signed out, the turn to Can’t reach OGS and its Retry, and a drop and restore that ends with Connected; on an iPad, the Now section's two rows and All activity, the game on screen left out of them, and in Thai at XL the section below the sidebar's last tab row. Phones on iOS 18 and 26 run fourteen of them, iOS 27 iPhones fifteen, and iPads eighteen on iPadOS 26 and seventeen on iPadOS 18; the rest skip there with their reason. The Mac runs only its own four, which build only for the Mac. Three need more of a run:

- `testTheBarHidesWithTheKeyboard` raises a docked software keyboard from Messages' player search, by typing a space, and checks that the bar goes, or lies covered with a bottom tab bar, and comes back after Cancel, in portrait and, on a phone, in landscape. Like `SidebarKeyboardUITests` it needs the simulator's hardware keyboard off, and it fails, rather than passing, when no docked keyboard appears. XCTest's typing disconnects a connected hardware keyboard on iOS 18.6 iPhones and on iOS and iPadOS 26.5, but not on iPadOS 18.6 or on iOS 27.0 and 27.2, where a run detaches it first, as the `activity-bar` phase does.
- `testTheIPadSidebarAndTheFloatingBar` runs on iPadOS 26.5 or 27.0 locally, never 27.2, whose sidebar turns stall XCTest, and skips on iPadOS 18, which floats the custom bar, in windows its simulator can't resize. It launches the app three times, with `several` and then twice with the live-game banner fixture and `--surround-activity-hidden-log`, once with `--surround-notices-force-custom-bar` too, resizing the window to 375 × 548 in each of those two: the floating bar goes as the sidebar starts to show and comes back once its hide completes, All activity's popover closes with a turn, the sidebar's toggle is a button again after one, and a game opened from Home and as a linked game keeps the board's size from its first layout, in the full-size window and in the small one, with the accessory as with the custom bar; last, a docked keyboard takes the bar away. On 27.0, which launches in landscape with the sidebar hidden, it shows the sidebar by its toggle first. It takes about 285 seconds on a local iPad simulator, and took 527 on a hosted iPadOS 26 runner on November 24. iPadOS keeps the size a window was resized to and gives it back on a later turn to portrait, even after a double tap filled the window, so after each small window, and in its teardown, the journey grows the window back to its full size with the grabber before it fills it; a fill alone would leave a later journey's turn to portrait in the small window.
- `testTheMinimizedBarKeepsItsCount` drags Home on an iOS 27 iPhone until the tab bar minimizes, then checks the inline bar's lead and +N, Can’t reach OGS with an enabled Retry after a drop, and the tab bar expanded before a tab is tapped. It skips before iOS 27 and on an iPad, and on the Duo checks that the bar never turns inline, since its rail never minimizes.

`testALinksGameShowsInATabNotShownBefore` guards the order of two things: the bar goes, then the tab comes. On iPadOS 27.2 the tab's own view told the container of the game, so the bar went inside that view's first layout. SwiftUI took the list it had just laid out for the way back from the game, emptied the tab's path, and the list showed without the link's game. The container now follows the window's stacks itself (`IPadTabContainer`). In trials only iPadOS 27.2 lost the game, and CI doesn't run iPadOS 27. A tab that the person left less than about a second ago comes before the bar goes: UIKit still has it in the window, on its way out. Taking the bar away lays the container out at once, and a game pushed in such a tab in that layout ended the app on iPadOS 26.5, so the container has UIKit select the tab first. That happened when a live challenge was accepted, another tab was chosen, and OGS's answer opened the game up to 0.7 seconds after that; a game that a tap or a link opened at that moment didn't cause it. No journey times that; `AppRouteTests.testAnOpensGameIsReportedOnceItsTabIsChosen` covers what both rules need, that an open chooses its tab before it writes the tab's stack.

The class takes about five minutes on a local iPhone simulator, and eleven on an iPadOS 26 one with the sidebar journey.

The Duo's two journeys, `testTheDuosBarKeepsItsWidth` and `testTheDuosDrawerStepsTheBarAside`, run only on the Duo, and only with `TEST_RUNNER_SURROUND_DUO_POSES=1`; elsewhere, and without it, they skip with their reason, so CI never runs them. XCTest can't set a Duo's pose, and `XCUIDevice`'s orientation doesn't turn it, so each journey asks for each pose it needs in the simulator's log, as `[DuoPose] <pose>` (`closed-portrait`, `closed-landscape`, `book-tall`, `book-wide` or `open-wide`), and waits up to two minutes for the app's window to take that pose's shape. Set it in Device Hub on the Duo's window: Closed, Partially Open for Book or Open, then Rotate Right for sideways or tall, and Controls > Rotate Left to turn back; by hand, or with a script that reads `xcrun simctl spawn <UDID> log stream --predicate 'eventMessage CONTAINS "[DuoPose]"'` and presses those buttons. The width journey launches Closed upright, turns sideways and back, launches again in Book tall, folds to Closed sideways and turns upright: Closed upright the bar is 290 points wide and on one line with the name, from launch, after a game, after a turn from sideways and after a fold from Book tall, and sideways it is 346. The drawer journey launches in Open wide, Book tall and Book: no bar while the drawer shows, and the bar back at the pose's full width about half a second after it closes. Once the app's window has moved between the Duo's displays, XCTest's taps each wait a minute or more for the app to settle, so both journeys launch the app again after each pose change. They take about 30 and 42 seconds. The class's other journeys run on the Duo in whatever pose Device Hub set: Closed upright the one-line bar has no Withdraw, so the Withdraw journey skips there, and the keyboard journey needs the hardware keyboard detached, as on iOS 27 iPhones.

`GameControlUITests` holds the control's journeys: the form it takes in a game's bars and in Zen, what a tap and a touch and hold do, where a switch goes, what the popover holds, and where a game says that its connection is down. The chip's tap switches games, so journeys that want the popover from it hold it, and the forms whose tap opens the popover are tapped. A game hides the tab bar, so `testTheChipSwitchesInPlaceOnHomesRoute` reaches Home from the public game's popover: Activity's correspondence row opens the most urgent correspondence game on Home's route and resets no stack, the chip there switches in place, and Public games still shows its game. `testTheControlOpensAfterActivitysRowLeftAWatchedGame` takes the same row, then opens the control's popover in the game the row opened, twice: it must open, stay and close. `testTheControlOpensAfterTheWindowsListOpenedAGame` takes the row from the window's own list instead, on Home and on Public games, and `testTheControlOpensAfterNewGamesListOpenedAGame` from the list inside New game. `testTheControlOpensAfterALinkLeftWhatAWatchedGamePresents` hands the running app a link to one of your games while a game you watch shows its Settings sheet, again over a clock's details popover, and again over Analyze's "Delete branch?" dialog. `testALinkClosesWhateverCoversTheWindow` hands it a link to the game you are in over that game's Settings, then one to another game over the game's menu. The share sheet closes the same way, and is checked by hand: it is the system's, and hosted simulators may draw it differently. An open comes to the front: it first takes away whatever covers the window's screens, and runs once nothing is left. UIKit keeps that list itself, from the window's root up: sheets, popovers, covers, alerts, dialogs, menus and the system's share sheet are all on it, so none of them reports anything (`NavigationService.windowPresentations`, whose rules `AppRouteTests` covers with a stand-in window). SwiftUI clears the flag of whatever UIKit takes away, as it does when a person swipes a sheet down. A popup whose binding ignores that comes straight back, and the open then waits until it gives up: let every such setter clear its flag. `AppRouteTests.testNoBindingHasAnEmptySetter` finds only the plainest mistake, a setter that does nothing. The app looks every 50 ms whether anything is left, and the open runs once three looks in a row find nothing: SwiftUI shows a sheet that was asked for under another one 50 ms after that one has gone. After 200 looks, ten seconds in which the app ran, the open runs all the same, and the log's `Navigation` category names what stayed. The Mac does the same, and needs to: in a small test app there, a push that came with a change of tab 0.1 s or 0.3 s after a sheet had begun to close could leave a blank page. A question made with `alert(item:content:)`, such as whether to resign, stays in front there when its flag is turned off, when its view goes and when its page is popped, and only UIKit's dismissal takes it away (macOS 27.2.1). An open waits the same way while a screen slides away, or a finger holds it on its way back (`WindowPresentations.screenLeaves`): UIKit takes the screen from its stack at once, SwiftUI writes the stack's path a moment later, and a game put there in between went with that screen. `AppRouteTests.testEveryOpenWaitsWhileAScreenLeaves` covers the rule with the stand-in window; no journey can time a link that closely. An open waits as well if the tab has changed within about the last tenth of a second (`NavigationService.tabChange`): a link took the window from Home to another tab, and before UIKit had shown that, an accepted challenge's game took it back and opened on Home. That broke Home's stack on iOS 18.6 and 26.5: after Back no later game showed on Home, and its list could stay without its tab bar. `AppRouteTests.testEveryOpenWaitsUntilTheTabBeforeItIsOnScreen` covers that rule, also with the stand-in window. The window takes a signed-out person from Profile and Messages back to Home at once. On an iPhone before iOS 27 that broke Home's stack in the same way after a link to Profile, so a link to either shows Home without selecting the other tab first (`testALinkToAnAccountsTabShowsHomeToAGuest`). An open that arrives while another waits takes its place. One that has run has its page, and a game that comes later fills that page alone, so it cannot be pushed over what was opened meanwhile (see “Game pages that load” below for when). A game you pick on a tab while an open waits ends that open, which would replace it a moment later: one picked on Home, in Public games or in your own Game history, on a profile or a biography pushed on a tab's stack, or with the control of Home's game (`NavigationService.gameIsPicked()`, `AppRouteTests.testAPickWhileTheWindowIsClearedEndsTheOpenThatWaits` and `testASwitchByHomesGameControlEndsTheOpenThatWaits`). A game picked on a stack in a sheet or a popover, as on a profile there, goes with it, and the open still runs (`testAPickInASheetLeavesTheOpenThatWaits`); the picker and the live rows in the popover of the control of Home's game change that game in place, which is a pick on Home. An open that waited pushes its game while the Activity bar's state is still settling, so an iPhone's tab container can set the bar's accessory just as the game's push is waiting: UIKit lays the container out inside that set, SwiftUI shows the game inside the layout, and the game asks for its tab bar to hide. Answered inside UIKit's own set, that left the bar drawn over the game with no accessory to clear, on the control on an iPhone on iOS 27.0 and beside the rail on the closed Duo. `DuoTabContainer` now keeps such a request, and any recompute, until the set has returned (`accessoryChangeInProgress`), and a clear that follows a set within half a second runs without animation; `assertTheControlOpens` checks that the game shows no Activity bar. Without the container's change the link's journey failed at that check on an iPhone on iOS 27.0, over the dialog, in the one run made; on the closed Duo it passed that run, though the bar was left there by hand and under a debugger. An open that only changes the game Home's route already shows, for one the app has a copy of, pushes nothing, and runs at once, while the window is being cleared or just after a change of tab, unless a screen slides away: then it waits like any other. Home's game changes in place only while it is the screen on top of Home's stack (`NavigationService.changesHomesGameInPlace`, which reads Home's own stack, `stack(for: .home)`): with a profile pushed over the game the same open pops the profile, and waits like any other. A sheet, a popover or a cover whose content has an `AppNavigationStack` at its root hands that stack the window's navigation (`takesNavigation(of:)`): Mac Catalyst first builds such content before its presenter's environment reaches it, when the window's root or a screen inside another sheet, cover or popover presents it, and the stack reads the navigation in that build. Before opens waited, a link over "Delete branch?", which iOS 27 draws as a popover, gave the pushed game three sets of bar items under a debugger, and an alert stayed up over the link's game. The chat's alert for a message or a shared variation that could not be sent shows only over its game's page with Chat open, and tells each failure once: OK ends it, and so does an open that takes the alert away or changes the game under it, so a failure that was shown never comes back over the next game or its own. One that comes while its page is away, or while Chat is closed, waits until Chat shows it (`ChatSessionStateTests`). On an iPhone before iOS 27, whose tab bar is SwiftUI's `TabView`'s, a link that opened a game on Home from a game in another tab used to leave the tab bar on screen, with or without anything presented: over the game's bottom bar on iOS 26, where the control then took no touch, and below it on iOS 18. SwiftUI gives every tab's request to the one tab bar as the request changes, whether or not the tab is selected, and the latest wins: at that time the link also popped the watched game, that pop ended after Home had asked to hide the tab bar for the linked game, and Public games, no longer selected, then asked to show it. A request made outside a stack takes the place of its screens' own, so there each tab's stack now asks for its screens, and only the selected tab's screens count: a tab that isn't selected keeps the request it last made while its screens still ask for that. Once they don't, and from the start where SwiftUI makes its view behind another tab, as after a sign-in, it asks for what the selected tab asks (`StackRouter.hidesTabBar(tabIsSelected:selectedTabHidesTabBar:)`, which `StackRouterTests` covers). A request simply kept would be applied first on the tab's return, and the tab bar would hide for a third of a second there, which a screen recording shows and no journey samples reliably. On those iPhones `assertTheControlOpens` checks that the game shows no tab bar and that none comes back. The watched game's link journey then goes back to Home, on to Public games, which must still show the watched game, and back to that tab's list; on those iPhones the game must show no tab bar, and that list's must stay. A link leaves the watched game in its tab, so no journey brings about such a pop any more, and `StackRouterTests` alone covers the rule. A menu used to stay over the link's game, and the share sheet while the game was pushed under it. A game pushed while a sheet or a popover closed could get more than one set of bar items from SwiftUI, with an earlier set left in no bar, and that set's copy of the control asked for the control's popover whenever the bar's own did: UIKit threw "UIPopoverPresentationController … should have a non-nil sourceView or barButtonItem set before the presentation occurs", which a crash report shows as `SIGABRT` under `-[UIPopoverPresentationController presentationTransitionWillBegin]` without the reason, or the two popovers closed each other and the window could present nothing more. Before Game Detail became the presenter, without the wait the watched game's journey fails on every iPhone from iOS 18 to the Duo, and so does the window's list on Public games on the iOS 27 simulators; on Home it fails on some runs only, and New game's passes on most, since the fault there needs slower timing than a simulator's, as under a debugger. Without the wait the link's journey failed in the one run made on each: on the closed Duo over the clock's details, its Settings case passing that time, and on an iPhone on iOS 27.0 over the Settings sheet (its dialog case was written later). iPads never showed it. The watched game's journey runs with a live game waiting, where a game you watch shows the control in every layout. With correspondence games alone and nothing waiting, a game you watch shows no control, not on the Duo's rail either, so that state has no popover to take the row from. `testTheIPadProfileSheetsChipClosesTheSheet` opens the finished game from the own profile's Game history in the iPad's account sheet, since an own profile lists no active games; its chip goes through Home, which closes the sheet. `testAGameOpensFromAProfileInTheRematchSheet` opens your own profile in the Rematch sheet and a finished game from it. On an iPad that sheet is narrow in a wide window. A screen pushed there used to get the window's size class first, so the game changed its bar items during the push, and UIKit ended the app on iPadOS 18. `testTheControlNeverHidesAnalyzeOrChat` opens the conditional-moves game in French, at the largest text size, with Flowing Ink, which adds an item of its own to the bars. At that size the chip in a phone's portrait bottom bar is 160 points from 402 points wide, 120 from 375 to 402 beside three modes and 44 below, and 96 in top bars; the journey checks that frame, that nothing folds into More, and that Analyze and Chat each open their panel from the bar, then repeats it in the landscape top bar. `testCantReachOGSOffersRetry` passes the outage's 30 s with `post(.passUnreachableDelay)` once the capsule says Reconnecting…. `testADropAndRestoreMovesTheStatus` posts the connection commands with `post(_:)`, as the cover's journeys post the superchat commands, and times what follows: the capsule must not show before 1.5 s, as the window's status waits 2 s, and the to-move clock's mark must show within 2 s; both delays are kept as attachments. Phones run 28 of the 30 journeys, skipping the account sheet's and the Mac's; iPads run 28, skipping the rotation journey, since an iPad keeps its bar when it turns, and the Mac's. The Mac, signed and under Automation Mode, runs only `testTheMacsControlOpensThePopover` and the Zen journey; the others skip with a reason. The class takes about fourteen minutes on a local iPhone simulator, of which the seven journeys above take about six, and took 13 to 16 minutes on hosted iPads on November 18, before they were added. CI runs it in each profile job's `game-control` phase, and six of its journeys, with the bottom bar's order and the own-game freeze regression, in the iPhone lane's game control step.

UIKit's list also has what is still opening or closing, and an open waits for that to settle. Before opens waited for it, a game opened 0.2 s after Home's Appearance began to open, or 0.3 s after a tap outside it, got three sets of bar items under a debugger on an iPhone on iOS 27.0. On the closed Duo so did a challenge's game when Appearance was tapped right after Accept, with the offline service's answer 0.35 s later (`--surround-activity-actions succeed`), and its control then presented three popovers and dismissed them all. No journey times an open that closely. In the tab container one function, `changeAccessory`, now runs both the bar's set and the unanimated clear after a fold or a turn, so what is asked inside either waits for it, and a tab-bar request goes before a recompute that waited with it (`ActivityAccessoryOrder.afterAccessoryChange`, in `ActivityBarModelTests`); before, that recompute ran first, from the record the request was about to change. By the code it set and cleared nothing more, since it read the records of the change just made. The host log of one unfold and one fold (iOS 27.1) shows no layout inside the unanimated clear: the layout comes inside the set that follows it. `openGameControlPopover` reads once whether the control is there. On an iPhone on iOS 27.0, about half a second after the control first shows in a game that was just pushed, the bottom bar is without its items for a tenth of a second: a test that looked every tenth of a second saw it in 5 of 38 runs. The helper used to read twice, and once the second read fell there, so it went for an overflow menu that was not there and its journey failed.

A demo belongs to its window (`DemoGameCoordinator`). In a single window, a link ends the demo and waits for its cover to close before opening the game. `testTheControlOpensAfterALinkClosedTheDemoGame` opens the demo from Settings, hands the app a link and opens the control in the linked game. It reaches Settings from the account menu where available or from the window’s own entries on an iPad or an open Duo.

On the open Duo, leaving the Settings tab used to dismiss the cover and present it again within 0.1 s, leaving the demo over the game as the game received 26 bar items. The closed Duo passed the same check in one run. Under a debugger on iOS 27.0, an iPhone installed the game’s five bar items three times while dismissing Settings and the demo. Waiting for dismissal installs them once and opens one popover.

On the Mac, the demo is a destination in the active tab. Back ends the session. Selecting another tab and returning keeps the board. A link routed through that same window clears its demo and store sheet. `StackRouterTests` checks those transitions and their isolation between windows.

On Mac and on iPad with multiple windows enabled, `AppWindowCoordinator` can route a link to a different window to preserve a demo or an edited analysis branch. The iPad journeys record the original session and the open sessions before opening the link. With multiple windows enabled, they wait for a new active session that still lists the original. Then they check the controls in the receiving window, close it with Command-W and verify that the original presentation is still there. If a check fails first, teardown looks for that specific new session before trying to close it. Closing the linked window also keeps iPadOS 18 from restoring both sides of Split View in the next test.

On iOS 27.2, opening a game link from another app over a locked theme’s demo could leave a visible game that took no touches. Settings and Game Options now push a locked tile’s page on the same stack as All themes. Home’s Appearance popover still uses a sheet because it has no stack.

`SurroundUITests/testNewGameKeepsItsFormWhileTheAppIsAway` chooses AGA in New game's advanced rules, leaves the app for the Home Screen for three seconds, and expects both the page and the choice to be there still. On iPads, and on iPhones with iOS 27, UIKit hosts the tabs. There a sheet that hung on the first screen of a tab's `NavigationStack` lost its state and its pushed screens whenever the app left or came back, light and dark switched, the device was turned, or an iPhone Duo was folded or unfolded (iPadOS 18.6, 26.5 and 27.2, iOS 27.2; December 2026). So the window shows Home's sheets (`HomeSheets`), as it does its own, and `AppRouteTests` fails a sheet, a cover or SwiftUI's own popover in the file of any tab's first screen but Settings'; `windowPopover` passes. The iPhones with iOS 18.6 and 26.5 kept such a sheet before that too, so the journey cannot show the fault there. A second sheet, which one of Home's opens, lost its pushed screens on those iPhones as well: `SupportSurroundUITests/testASheetOverSettingsKeepsItsPageWhileTheAppIsAway` opens All themes in Support Surround over Settings on an iPhone, and leaves the app in the same way. Hanging Home's sheets around its stack, instead of from the window, would pass New game's journey and fail that one. A popover has to hang from its button, so Home's Appearance takes the window's environment instead (`windowPopover(isPresented:content:)`). `DemoGameUITests/testWhatHomesAppearanceOpensStaysWhileTheAppIsAway` opens a locked theme's page from it, the demo game over that and the page that Unlock opens in the demo, leaves the app, and then goes back through them one by one.

Game Detail presents the in-game Activity list once, outside the toolbar. During a push SwiftUI can install the same toolbar item in multiple bars. A detached bar could present and immediately dismiss a second popover, or crash on the next hold. The toolbar now opens the list and supplies its anchor. The navigation wait still applies. Both iPhone CI versions exercise the switch from a watched game through Activity’s correspondence row and check that the new game’s popover stays open, closes and reopens.

On the in-game control's chip a tap switches games, and a touch and hold of half a second or more opens the popover. A busy app handles a finger late, so by the app's own clock a hold could pass for a tap, and a quick tap for a hold. So a gesture recognizer on the button tells `GameControlPress` of the finger, and once the finger has left, its own touch says how long it was down. SwiftUI's long press goes by the app's clock too and can fire while a quick tap's lift still waits, so it opens the popover only in the next frame, and only if the finger still rests then. `GameControlModelTests` checks that with frames of its own. No unit test covers `GameControlNextFrame`, which waits for the frame in the app, and a journey's single tap can miss a mistake there. In a UI-testing launch on an iPhone or iPad the app stops with “The control's press has no finger” if the control takes a press whose finger it never saw, since a hold could then pass for a tap again. Two journeys of `GameControlUITests` keep the app busy as a finger comes down (`LateFingers`). `testAHoldThatTheAppSeesLateOpensThePopover` launches with `--surround-late-fingers 0.7`: the app stands still for 0.7 seconds before it handles the finger. `testATapWhoseLiftTheAppSeesLateSwitches` launches with `--surround-late-lifts 0.7`: the app stands still for 0.7 seconds right after it has handled that the finger came down, so a quick tap's lift waits. Both flags take a number of seconds above 0 and need a UI-testing launch; otherwise the app stops at launch.

Three iPhone journeys in `DemoGameUITests` open the locked Frost & Pine demo from different places.

- `testGameTakesTouchesAfterLinkOverLockedThemeDemo` uses the strip in Settings and checks that the page was pushed.
- `testGameTakesTouchesAfterLinkOverHomeAppearanceDemo` opens the page as a sheet from Home’s Appearance popover.
- `testGameTakesTouchesAfterLinkOverHomeAllThemesDemo` opens All themes from that popover and selects the tile inside the sheet.

Each journey backgrounds the app and opens a game link. The app has a shared 30-second deadline to return to the foreground, show the linked game and dismiss the demo. Each of two holds on the game control must open a popover that stays open for three seconds and accepts dismissal. Tapping Back must return to Home without reopening the demo.

Felt Meadow's clocks and player chips share an opaque wool surface in Home and Game Detail. `ArtboardPhoneAuditTests/testFeltMeadowHomeCompact`, `testFeltMeadowHomeLarge`, and their `testFeltMeadowNightHome…` counterparts capture low-time, paused, scoring, and unknown-clock fixtures through the display mode in Home's real Appearance popover. Inspect the fibers, names, warning colors, and turn outlines alongside the Game Detail theme audits. `SurroundThemeTests/testFeltControlMaterialKeepsTextReadableAcrossSizesAndAppearances` checks native rendered pixel extremes under the text at Home/header/full-card sizes, plus the broad light/dark fiber contrast so the texture stays noticeable. It also checks the solid material used with Reduce Transparency or Increase Contrast. Loose edge fibers follow the original stone alpha and each control’s rounded outline. `testFeltStoneFibersFollowSourceAlphaAndStayStableWhileResizing` checks attached, bounded strands; `testFeltControlFringeIsVisibleOutsideTheBodyAndAbsentInFallback` and `testFeltStoneFringeDisappearsBelowDetailThresholdAndWithoutShadows` verify native fringe pixels and their solid fallbacks. Inspect sparse tufts along the silhouette, with no floating hairs, uniform halo, clipping, or shifted markers.

Frost & Pine uses the same opt-in audits with `--surround-ui-theme frostPine`: `ArtboardPhoneAuditTests/testFrostPineThemeStates`, `testFrostPineThemeScoring`, and `testFrostPineThemeSmallPhone`, plus their `testFrostPineNightTheme…` counterparts. `testFrostPineBoardMarkerGallery` captures 20, 13 and 7 pt cells in both appearances. iPad has `testFrostPineThemeOrientations`, `testFrostPineThemePanels`, their night counterparts, and `testFrostPineThemeNarrowWindow`. Duo has `testFrostPineThemeStates` using the same operator-selected physical pose contract. Attachments use `frost-pine` suffixes. Inspect pale ice boundaries, native markers and fixed scene anchors as well as geometry and retained state. `SurroundUITests/testFrostPineBoardDepthKeepsMovesAligned` uses the shared board-depth interaction audit for Frost & Pine in both appearances.

`ArtboardPhoneAuditTests/testFrostPineControlInteractions` checks full and inline Frost clock details plus avatar and name profile navigation, retaining the board position after returning. Its four screenshots supplement the day/night material audits; passing taps alone do not establish snow or text readability.

Garden additionally has these night/appearance selectors (prefix with `SurroundUITests/` for `-only-testing:`):

- `ArtboardPhoneAuditTests/testRakedGardenNightThemeStates`: fixed dark Play, Chat, Analyze and Zen in both full-size phone orientations.
- `ArtboardPhoneAuditTests/testRakedGardenNightThemeScoring`: fixed dark stone removal and score details.
- `ArtboardPhoneAuditTests/testRakedGardenNightThemeSmallPhone`: fixed dark SE-size Play, Analyze and scoring.
- `GameDetailIPadArtboardAuditTests/testRakedGardenThemeAppearanceContinuity`: no fixed appearance override. Keeps Play mounted through day-to-night and native rotation, then retains the selected Analyze branch through night-to-day and returns to Home. It first confirms that Home follows a live appearance change, then checks rendered board brightness as well as position, clocks, selection and board geometry, and restores the original device appearance/orientation even after a failure. `XCUIDevice.appearance` reports a requested style even when the Simulator does not apply it: throughout a newly created device's first boot (seen on iOS 26.5 and 27.2), every request times out and Home stays unchanged. Boot such a device once and restart it before running this audit.

Studio uses the same bounded fixture routes. Compare daylight and Moon Window
in the same game. The window, maple shadows, mat joins and plants stay put
when the appearance changes. The six 2:1 mats form a single 4:3 room. A narrow
window crops the right side and a wide one crops the bottom. In a wide
window, check that the two middle shoji sit in front of the outer panels.
Their lower rails meet at a fine vertical seam. The groove in the sill
should be visible to the left and right and disappear under both doors.
At each overlap, look for a strip of the rear upright behind the front one.
In phone portrait, check the left overlap and the open stretch of track.
The thin lattice ends on each rail, with a wooden face above its narrow
contact shadow.

The two top mats should meet at a plain seam. Look for single cloth along a
long-to-short join and two strips of cloth where long edges meet. The ridges
should remain visible under the window and vary between the two central
mats. On the side mats the ribs run vertically. Inspect them at native
scale for diagonal scratches or overly prominent crosswise stitches. The
maple shadows should have soft tips even just below the sill above Black's
clock. Check that the lobes remain distinct and the long shadows fade
smoothly across the sill and floor.

Inspect the soft reflections on the shoji sill and both lossless plant
cutouts, including the gaps between leaves, fine twigs and bark in the
lower-left corner and the leaf tips over the upper rail. At phone size,
check the short kaya fibers, straight dark grid, slate rims and shell bands
around the last-move ring. The four daylight slate variants have soft,
broad highlights over distinct mineral grain. On a full-width 13-inch
iPad, compare 7×7 with 9×9. The former uses 384 px faces, the latter 256 px.
Look for short shell markings that taper into the longer bands without
square ends, especially on the larger stones. As the board resizes,
each point should retain its variant, lighting and transparent margin.
In Dark, the window lights the upper-left edge of the warm wood,
the grid gets slightly heavier and both clocks use light digits.
White's clock and name chip remain lighter
than Black's. Check both the normal and urgent clocks, including the leading
edge of the running clock. In the 17 pt dense marker fixture, inspect the
coordinates against both the lit corner and the darker grain. Daylight
uses dark ink and Moon Window uses pale ink. In Moon Window, compare the
wood behind 19 and 18 with the rim on an unlabeled board. The texture
under the labels keeps its natural brightness even near the bevel.
At 13 and 7 pt the board and stones stay solid.
Regenerate the two picker previews after changes to the Studio drawing code.

Additional Studio selectors include the following tests.

- `ArtboardPhoneAuditTests/testSurroundStudioNightThemeStates`: eight fixed-dark captures covering Play, Chat, Analyze and Zen in both full-size phone orientations.
- `ArtboardPhoneAuditTests/testSurroundStudioNightThemeScoring`: two fixed-dark captures for stone removal and score details.
- `ArtboardPhoneAuditTests/testSurroundStudioNightThemeSmallPhone`: three fixed-dark SE-size captures for Play, Analyze and scoring.
- `ArtboardPhoneAuditTests/testSurroundStudioNightThemeControlStates`: three fixed-dark captures for both urgent clocks and disconnected scoring with disabled Accept.
- `ArtboardPhoneAuditTests/testSurroundStudioNightBoardMarkerGallery`: twelve fixed-dark offline gallery captures (four core/interaction panels at each of 20, 13 and 7 pt cells) on a full-size phone in portrait. The same marker samples cover detailed stones and both compact solid-board sizes. Pixel assertions verify that both page and board actually use the dark palette.
- `GameDetailIPadArtboardAuditTests/testSurroundStudioThemeAppearanceContinuity`: no fixed appearance override. Reuses the Garden device getter, Home, rendered-brightness and game-state checks. Keeps one Play game mounted through five panel states in day and five in night, rotates it in night, then retains a selected Analyze branch through night-to-day and returns to Home. Fourteen captures cover the sequence. The app must be foreground for the rendered-board checks; teardown restores the original device appearance and orientation.

Night phone attachments use `raked-garden-night` or `surround-studio-night`; iPad continuity attachments identify day/night explicitly. Inspect the actual rendered transition after caches are warm, not only attachment names or state assertions. Nominal palette tests do not measure composited glass, every texture pixel, or native antialiasing. Night selectors do not change the physical Duo pose.

Check the executed test count as well as the exit status. On the iOS 18.6 SE runtime, the Studio small-phone selector without parentheses returned success with zero tests. The quoted argument `'-only-testing:SurroundUITests/ArtboardPhoneAuditTests/testSurroundStudioNightThemeSmallPhone()'` selected and passed the test.

Felt Meadow uses the same fixture helpers. Its phone selectors are `testFeltMeadowThemeStates`, `testFeltMeadowThemeScoring`, `testFeltMeadowThemeSmallPhone`, and `testFeltMeadowThemeControlStates`; each also has a `testFeltMeadowNight…` counterpart. `testFeltMeadowBoardMarkerGallery` and `testFeltMeadowNightBoardMarkerGallery` capture 20, 13 and 7 pt cells and check the rendered page/board palette. The iPad suite adds day/night `testFeltMeadowThemeOrientations` and `testFeltMeadowThemePanels`, plus `testFeltMeadowThemeNarrowWindow` for the native 375 × 548 window. Both phone and iPad expose `testFeltMeadowThemePanelTransitions`; Duo exposes day/night `testFeltMeadowThemeStates` for the selected physical pose. Day/night unit coverage in `SurroundThemeTests` checks compact marker contrast, control roles, artwork alpha footprints and stitched-grid bounds; the stitch overlay is detailed-only at cells of 14 pt and above.

For a focused full-size phone run, add these selectors to the normal UI-test command with `TEST_RUNNER_SURROUND_ARTBOARD_AUDIT=1`:

```sh
'-only-testing:SurroundUITests/ArtboardPhoneAuditTests/testFeltMeadowThemeStates()' \
'-only-testing:SurroundUITests/ArtboardPhoneAuditTests/testFeltMeadowThemeScoring()' \
'-only-testing:SurroundUITests/ArtboardPhoneAuditTests/testFeltMeadowNightThemeStates()' \
'-only-testing:SurroundUITests/ArtboardPhoneAuditTests/testFeltMeadowBoardMarkerGallery()' \
'-only-testing:SurroundUITests/ArtboardPhoneAuditTests/testFeltMeadowNightBoardMarkerGallery()'
```

Night Garden follows system appearance with `--surround-ui-theme nightGarden`. Use `--surround-ui-appearance light` or `dark` for deterministic captures. The Light board is finely etched sage glass with a thin bronze edge; Dark reduces the same scene, board and crystal lighting without changing their geometry. Its phone selectors are `testNightGardenThemeStates`, `testNightGardenThemeScoring`, `testNightGardenThemeControlStates`, `testNightGardenThemePanelTransitions`, and `testNightGardenBoardMarkerGallery` in `ArtboardPhoneAuditTests`. The scoring, transition and marker selectors also have `testNightGardenNight…` counterparts. The marker audit captures native 20, 13 and 7 pt cells in both appearances. Both phone panel-transition tests use the real device appearance, omit the fixture appearance override, and restore the previous appearance afterward. Run `testNightGardenThemeSmallPhone` separately on an SE-size simulator. `GameDetailIPadArtboardAuditTests` adds `testNightGardenThemeOrientations`, `testNightGardenThemePanels`, `testNightGardenThemePanelTransitions` and `testNightGardenThemeNarrowWindow`, plus Dark panel and transition counterparts. Run the narrow-window selector last, in a separate invocation, because iPadOS remembers window bounds. If restoration fails, restore Full Screen through the native window controls and rerun. `GameDetailDuoArtboardAuditTests/testNightGardenThemeStates` and `testNightGardenNightThemeStates` use the operator-selected physical pose, with the same prerequisite above. Attachments use `night-garden` and `night-garden-night` suffixes. Inspect scene anchors during panel transitions, crystal silhouettes, the thin edge, marker casings and solid compact boards. `SurroundThemeTests` covers both palettes, readable controls and role colors, Light/Dark scene grading, opaque scene/board assets, equal centered stone alpha footprints, and compact marker contrast for every registered theme.

Christmas Keepsakes is a paid theme and follows system appearance with `--surround-ui-theme christmasKeepsakes`, which also counts it as owned for the run; use `--surround-ui-appearance light` or `dark` for deterministic captures. In `ArtboardPhoneAuditTests`, `testChristmasKeepsakesThemeStates` covers Play, Chat, Analyze and Zen in portrait and landscape, `testChristmasKeepsakesThemeScoring` covers scoring, and `testChristmasKeepsakesThemeControlStates` covers urgent and disconnected clocks. Each has a `testChristmasKeepsakesNightTheme…` counterpart. `testChristmasKeepsakesThemePanelTransitions` and `testChristmasKeepsakesNightThemePanelTransitions` retain one game through Play → Chat → Play → Analyze → Play in both orientations, using real device appearance with no fixture override and restoring it afterward. `testChristmasKeepsakesBoardMarkerGallery` and `testChristmasKeepsakesNightBoardMarkerGallery` capture the four native marker panels at 20, 13 and 7 pt; inspect cranberry/ivory silhouettes, restrained glass reflections, the fine dark-pine grid and every marker casing. Run `testChristmasKeepsakesThemeSmallPhone` separately on an SE-size simulator. In `GameDetailIPadArtboardAuditTests`, use `testChristmasKeepsakesThemeOrientations` and `testChristmasKeepsakesNightThemeOrientations`, both `testChristmasKeepsakesThemePanels` and `testChristmasKeepsakesNightThemePanels`, then `testChristmasKeepsakesThemeNarrowWindow` in a separate final invocation. In `GameDetailDuoArtboardAuditTests`, run `testChristmasKeepsakesThemeStates` and `testChristmasKeepsakesNightThemeStates` once per operator-selected pose using the same prerequisite above. `testChristmasKeepsakesNightBackgroundComposition` keeps the selected Analyze variation through native sidebar opening/closing and portrait rotation, checking the stationary landscape board and capturing all four states. The Winter Window scene integrates evergreen branches, berries and burgundy ribbon along the frosted upper-left window sill, with contact shadows baked into the room background and quiet wood grain around the board. Larger viewports reveal more of that scene at its established material scale. Gifts, their contact/cast shadows and the window are integrated into four opaque room photographs. The selected photograph depends only on viewport shape/size, with compact compositions for a short side at most 560 pt or width at least 1.8 times height. Bottom-leading cropping and a reference-height cap preserve the window on short screens; larger viewports reveal additional art at the established scale until coverage requires enlargement. Game Detail on an undivided phone opts into a wide compact-landscape crop that reveals more frosted glass by moving the photograph down by up to 12% of the viewport height, capped to retain full coverage. The reveal eases in between aspect ratios 1.5 and 1.75; narrower landscape poses such as closed Duo keep their crop even when no division intersects the viewport. Its scale and material-light coordinates stay fixed; gift bases may be partly cut off. Portrait, divided displays, iPad, Home and picker previews retain the default crop. Panels, board geometry, toolbar visibility and Zen never reposition or resize the room. Rotation may select another composition. Inspect recognizable default Play gifts, a clear tabletop gap from the landscape window, matching focus/light, and continuous edge fading across wood and gifts. Partial content coverage or viewport cropping is acceptable. Compare exposed artwork across retained-game panel transitions and normal/Zen captures, plus short portrait and wide windows. The native board remains muted pine enamel with a dark-pine grid and slim champagne edge in both appearances. Focused room tests cover composition selection, finite full coverage, bottom-left anchoring, stable scale, short/wide window retention, and four distinct opaque square assets. `SurroundThemeTests` covers both palettes, control and role contrast, centered glass assets, opaque board/room assets; the shared compact-board and sound tests include this theme automatically. Its artwork, thumbnail and sound banks are in `Assets.xcassets`.

A standing Christmas tree peeks through the right scene edge, with tiered boughs and vertically hanging ornaments; its trunk and lower cut edge remain offscreen. The transparent portrait artwork preserves its aspect ratio, caps its physical size on larger screens and uses only viewport geometry, so panels and Zen do not move it. It shares the room's appearance grade and sits below the existing light, edge fades and all game content, with no tabletop contact shadow. Inspect its upright silhouette, narrow reach and readable ornaments at logical phone size, after rotation and on iPad; it must not read as a branch lying on the table. `testChristmasKeepsakesTreeKeepsBoundedAspectAndViewportEdge` covers proportions, bounded reach, rotation, larger windows and invalid geometry. `testChristmasKeepsakesTreeAssetIsCachedAndTransparent` checks cached portrait artwork, transparent room openings and visible boughs within the native crop. Refresh native theme-picker thumbnails when this scene artwork changes.

Winter Window uses one stationary upper-left daylight field across the tabletop, gifts and material surfaces. Inspect the directional transition and deeper lower/right wood at native scale in both appearances, including Play, Chat, Analyze and Zen. Sparse, partial frost-crystal shadows should be discernible within the light without becoming crisp decorative stamps. The room field keeps its established square scene coordinates independently of the photograph crop and fades beneath top chrome. Clock, identity, Chat and Analyze backgrounds sample the same scene coordinates beneath their labels; stronger room shading never washes over text. Cranberry and ivory glass have separate shade caps, and legacy pigment cards use a lower light cap. Main and miniature boards naturally occlude this background lighting, so compact boards retain solid rendering. Increase Contrast and Reduce Transparency suppress both room and material illumination. The focused lighting regressions compare differently positioned surface crops across all profiles and both appearances, verify opaque board/stone preservation with a wrong-layer positive control, and test the accessibility policy. Board pigment, stone centers, compact stones and alpha remain exact. Detailed stone shoulders allow at most two RGB byte levels with a weighted error budget of 0.005 per shoulder pixel; any changed slab also requires an exact untinted control, and the wrong-layer control must exceed that local allowance. Check visual continuity and readability separately in native captures. The original background safe-area behavior is retained; card illumination requires the Game Detail context, while native theme previews include the illuminated room.

Paper Blossoms is Debug-only (`--surround-ui-theme paperBlossoms`) and follows the selected appearance. Its rice-paper board keeps a straight native vermilion grid and image-based ink/ivory folded stones at detailed sizes; boards below 14 pt cells use solid colors. `ArtboardPhoneAuditTests/testPaperBlossomsThemeStates` and its `Night` counterpart capture Play, Chat, Analyze and Zen in both orientations; the same suite has scoring, control-state, small-phone, panel-transition and day/night marker-gallery selectors. iPad offers `testPaperBlossomsThemeOrientations`, day/night `testPaperBlossomsThemePanels`, and native narrow/tall-window selectors that restore the full window. Duo offers day/night `testPaperBlossomsThemeStates` using the physical-pose contract above. Inspect the paper garden at phone, tablet and divided-display sizes: decorations stay behind the playing surface and controls, lanterns and buildings preserve their proportions, and dense stones, move labels and scoring marks remain distinct. Theme tests cover compact contrast, control roles, opaque paper, transparent stone padding and scene proportions; the native marker export also accepts `paperBlossoms`.

Golden Crumb is available in Debug with `--surround-ui-theme goldenCrumb`. A fold of dusty-blue linen occupies the upper-left corner of the walnut workbench. Check that bare wood separates its stitched hem from the flour on the running clock in Play and Analyze. The fluted cutter, pastry and chocolate occupy the other three corners in both orientations. The native board scores the shortbread at each intersection spacing. Below 14 pt per cell the board, grid and stones are solid. The phone, iPad and Duo artboard suites offer `testGoldenCrumbTheme…` selectors for the existing offline layout journeys. Use the phone scoring and iPad panel selectors to inspect the dark appearance.

Golden Crumb’s cocoa and vanilla clocks and player chips share a stamped biscuit rim. `testGoldenCrumbStampedClockAndPlayerInteractions` opens both the full and inline clock details and the player profile from the name and avatar.

Whittled Woodland is available in Debug with `--surround-ui-theme whittledWoodland`. It follows the system appearance. The native grid, whittled maple edge and walnut/birch stones switch to solid rendering below 14 pt per cell. The phone, iPad and Duo artboard audit classes each have `testWhittledWoodlandTheme…` selectors. Use the phone states and scoring selectors for Play, Chat, Analyze, Zen and scoring, the iPad selectors for both orientations and the narrow window, and the Duo states selector for the configured physical pose.

The clock blocks have a deeper bevel than the player chips. Only a running clock carries the turn inlay. In sudden death the inlay uses the warning color. The Woodland control tests in `SurroundThemeTests` check the inset contour at 2× and 3× and measure text contrast against the rendered walnut and birch grain.

Sakura Stream is Debug-only (`--surround-ui-theme sakuraStream`) and follows the selected appearance. Its ivory ceramic board has an exact native dark-plum grid and opaque oxblood/pale-pink stone artwork; cells below 14 pt stay solid. Small drifts of pink phlox break up the green riverbank beside turquoise shallows and rounded pebbles. Check leaf and flower detail at native size on a tall phone and a 13-inch iPad. In portrait, look for a drift of flowers between the clocks and the board, with greenery visible between the lower branches. In landscape, check the pebbled shoreline beside the clocks. Four corner boughs frame the board, with two longer branches on larger screens. A uniform, viewport-only crop keeps water at the top in portrait and the left in landscape, clear of the default Play board; the enlarged iPad portrait Zen board can reach the shoreline. `ArtboardPhoneAuditTests/testSakuraStreamThemeStates` and `testSakuraStreamNightThemeStates` capture Play, Chat, Analyze and Zen in both orientations; the suite also offers scoring, control-state, small-phone and panel-transition selectors. iPad offers `testSakuraStreamThemeOrientations`, day/night `testSakuraStreamThemePanels`, and native narrow/tall-window selectors. Duo offers day/night `testSakuraStreamThemeStates` using the physical-pose contract above. Inspect the stream and blossoms behind the controls, side-colored player identities, dense pink/oxblood groups, and every marker at 20, 13 and 7 pt in Light/Dark. The native marker export accepts `sakuraStream`. Unit tests cover compact contrast, role/control contrast, matching opaque stone footprints, ceramic board opacity, finite full-viewport scene coverage, default-board water clearance and native scene rendering.

Night Garden clocks and player chips use generated amethyst/champagne satin-glass
panes. Check broad peripheral facets, quiet text centers and the thin lower edge
at logical phone size. Regular and compact versions share their artwork; fixed
corner slices keep compact Home clocks, toolbar chips and constrained columns
from stretching the facets. All artwork and state rings stay inside existing
control bounds. Inspect the gold running cue, red urgent cue, paused clocks,
scoring, long names and large text in both appearances. Increase Contrast and
Reduce Transparency use solid faces. Native pane tests cover text-reserve
opacity/contrast, accessibility fallbacks, bounded geometry and cached assets.

Koi Pond is available in Debug with `--surround-ui-theme koiPond`. Its phone, iPad and Duo `testKoiPondTheme…` artboard audits use the existing offline journeys above. In the Play, Chat, Analyze and Zen snapshots, check the school against the horizontal size class. Compact has two koi beneath the detailed board and three outside it. Regular has three beneath the board and four outside. Compare against the 13 pt and 7 pt marker gallery boards, which use solid colors. Reduce Transparency gives the full-size board an opaque face.

With Koi Pond set to Whole app, check Home, Welcome, Settings, Public games and Game history in both appearances. For offline motion checks add `--surround-koi-swim-preview` to the launch arguments. Look for koi swimming behind the scrolling cards and keeping their red or gold markings as they cross the center. On Home, compare them with the still silhouettes inside a large game preview. Switch tabs or push a game, then return. A page kept in the stack should resume its school where it paused. With Reduce Motion on, both fish and reflections should hold still.

For memory comparisons, use the same physical device, display, orientation and appearance for both builds. Launch compact Home and the active game board separately with `--surround-koi-swim-preview` and Reduce Motion off. Let each scene settle for 7 seconds, then record the app’s physical footprint once a second for 16 seconds. Compare the median for each run, repeat with fresh launches and check that the pond still draws about 20 times per second. Run the same fixtures without the preview flag for a still reference. A separate full-screen canvas for the bed or bank can raise the steady footprint even when its artwork never moves.

In Light, compare the open water with the shallows below the lilies. The rocks should still catch the sun without outshining the koi. Check that headings directly over water use light lettering, including the large title on a closed Duo. Cards and the collapsed navigation title should keep dark lettering.

In live Game Detail, open the same game twice. Once the board appears, look for one koi already swimming beneath the glass and one at the surface, or two at the surface in regular width. With enough clear water the opening school favors different markings, often including gold. A crowded layout can leave fewer fish in view. The other koi should enter nose-first at varied angles. The opening positions and courses should vary between visits.

Check Deep Swim in Light and Blue Hour in Dark. The dark grooves in teal glass turn silver on slate blue. At detailed sizes, both pebbles should keep their photographed reflections, mineral grain and contact shadows. White should keep its cream color. Follow a fish across the board edge. Its markings should disappear under the glass while the same head, fins and tail continue as a muted silhouette. Watch the last-move ring and nearby empty intersections through a crossing. Switching appearances during a game should leave the shoreline and swimming paths in place.

Check the glass rim in both reading directions. The glint should remain toward the lilies at the upper left, with a darker lower lip and a thin line of reflected light inside it. Check that the bevel stays outside the first grid line and that the glass remains opaque with Reduce Transparency.

In Blue Hour, follow the crescent from Play into Chat, Analyze and Zen, then back to Play. Its reflection ripples in the same spot in the window, even if Chat hides the board or Zen moves the background. Controls can cover it and the glass can dim it beneath the grid. Rotating or resizing the window gives it a new place. Look for a silver glint on the glass edge nearest the crescent. On nearby black and white stones, a faint cool tint should fade from the moon-facing edge toward the center without adding a second bright spot. Clock and player faces, app controls, Chat and Analyze should catch the same light behind their labels. The lighting should stay still while the water ripples. Check that small boards remain solid and that the extra light disappears in daylight, with Increase Contrast or with Reduce Transparency. The opt-in `ArtboardPhoneAuditTests/testKoiPondMoonAcrossPanelsAndZen` captures this sequence in both phone orientations with live motion.

In both appearances, watch the water near the bank for at least 16 seconds. The app generates the reflections on the swim clock. They should move gently over the fish, remain visible across white scales, loop smoothly and stay behind the shoreline. Watch a surface koi push off. A faint curved ripple should spread where its tail changed direction and fade within 1.25 seconds. If a fish crosses the ripple, the ripple should stay visible over it. The deeper koi should leave no trail. The submerged rocks, lilies and grid should stay still. Background and resume the app to check that fish and light pause together. Reduce Motion should hold the scene still. Increase Contrast and Reduce Transparency should each suppress the ripples and crescent. Picker thumbnails and fixed captures use the first frame of the reflections.

On Home and in Game Detail, follow a koi for about half a minute. Watch for a steady cruise with shallow beats, a slow drift with a small correction, a single flick followed by a long glide, two kicks separated by a short pause, and a stronger run of several strokes. Koi choose the order independently. Check that the nose leads through straight runs, broad turns and gentle S-curves. The first kick's ripple should fade naturally if the fish kicks again before it disappears.

Follow a visible koi from Play into Chat or Analyze, then rotate or resize the window. Its position, heading and size should stay continuous until its tail clears the window. Toggle Zen while the koi is near the board edge and check that it follows the same path. With Reduce Motion enabled before opening the game, the pond should open with visible koi and their positions should stay fixed as you switch panels. Offline UI tests use the fixed composition by default. Add `--surround-koi-swim-preview` to a Debug offline Game Detail fixture to review live motion. Watch for a crossing through the gap between the two clock faces or below a bamboo ledge. On spectator artboard 46, check the open water beside More where artboard 1 shows Next. App Store captures and theme thumbnails keep the fixed composition.

Koi Pond clocks use the player chips’ charcoal and cream stone faces. Each rests on a fixed bamboo ledge in the gap below the face. Check that the running ledge is honey-colored and the waiting ledge is smoked. Pausing the clocks leaves both ledges smoked. Check full, compact and inline layouts for stationary faces and countdown positions when the turn changes, and for warning-colored time in sudden death. `testKoiPondClockAndPlayerInteractions` checks the full and inline ledges, clock details and both profile entry points on the player chip.

### Game pages that load

A game the app has no copy of, such as a link's or the one an accepted challenge has just started, has its page at once. The page loads the game, shows it, or says that it could not be loaded, and Back takes the page and its load away. The user's own game can also come by the socket, before that load answers or after it failed, and then shows there. A game that comes changes its own page only, once no later open is clearing the window and no sheet or popover is on its way in or out. Until it comes the page hides the Activity bar and the tab bar, as Game Detail does, and says Reconnecting… or Can’t reach OGS, with Retry, itself, unless the Now section beside it does. Offline a fetch fails at once. With `--surround-held-game-fetches` (Debug) it stays on its way until `post(.answerGameFetches)`: then a finished fixture game comes, or the game an accepted challenge started, and any other fetch fails. A fetch begun afterwards, by Try again too, is held again. With `--surround-game-fetch-answer-delay <seconds>` as well, each fetch also ends by itself that long after it began. In such a run the started game isn't in the app when Accept answers, as on OGS, whose next update brings it. Wait for `gamePage.loading` before posting. Six journeys hold a fetch, on iOS only, since the Mac's cannot post: `SurroundUITests/testALinkedGameLoadsOnItsOwnPageOverAGame`, `testAFailedLinkedGameGoesWithBack`, `testALinkedGamesPageSaysThatOGSCantBeReached` and `testAGameThatComesLateLeavesWhatWasOpenedMeanwhile`, `ActivityListUITests/testAnAcceptedGameThatMustBeFetchedLoadsOnItsPage`, and `GameControlUITests/testTheControlOpensInAGameThatComesAsItsPageSlidesIn`, whose game is asked to come 0.2 s after its page was put, usually while SwiftUI still slides the page in; the journey does not check the moment. `AppRouteTests` and `NavigationTwinTests` cover every kind of open without views. `OGSServiceIsolationTests` covers the app’s own copies of a game, of which a stored one counts only for a player of that game, a game that comes by the socket, and what a window lets go of as its account changes, there or in another window.

### Board marker matrix

Night Garden uses one pair of satin-cut glass stone images at every detailed
size. The broad asymmetric planes, soft upper-left reflection and natural
shoulder shading should read as the same material on phone and tablet boards.
Check clustered amethyst and champagne stones using
`--surround-board-marker-export-themes nightGarden` and
`--surround-board-marker-export-groups stone-groups,dense-position`.
The `glass-group` and `glass-group-artwork` samples share their position, images,
spacing and shadows. Both use artwork-only shading for this theme, so their
rendered boards should match; compare retained builds for artwork revisions.
Inspect 14, 20, 30, 40 and 64 pt cells in Light and Dark for clear boundaries,
opaque faces, legible markers and correctly faded removed stones. There is no
size-dependent artwork blend or added bright contour. Below the 14 pt detail
threshold, the board and stones remain solid; include 7 and 13 pt to check that
fallback. Refresh the native picker previews after changing either stone image.

Christmas Keepsakes uses painted wooden ornament clocks (including Home clocks) and player chips, with no ropes, drilled holes or attachment tabs. Inspect their fine horizontal paint/grain, clipped corners and exposed natural-wood bevels at logical phone size. Regular clocks and row player chips retain their lower thickness and contact shadow within the existing 7 pt allowance. Explicit compact profiles keep the wood inside the original bounds in Home/inline clocks, constrained clock columns, and vertical/header/avatar-only player chips. Painted text reservations remain unchanged; fine grain should match the selected painted finish rather than rough bare stock. Native text reservations, hit targets and semantic clock rings remain unchanged. Increase Contrast or Reduce Transparency uses exact solid faces without texture or bevels. `testChristmasKeepsakeOrnamentTextRegionsStayOpaqueAndReadable` covers actual text reserves, role/status contrast, opacity and solid fallbacks. `testChristmasKeepsakeOrnamentsKeepVisibleWoodAndBoundedDepth` checks visible wood material, paint grain, bounded depth and compact suppression; `testChristmasKeepsakeOrnamentAssetsLoadOpaqueCachedTextures` covers packaged texture integrity and reuse. The two material sources are in the Debug catalog; cookie textures are not packaged.

The Christmas board uses a shallow biscuit-tin sidewall with a rolled metal lip around the existing pine enamel. It shares the shipping board-depth geometry, grows continuously above the detailed-cell threshold and caps thickness at 7 pt. Geometry tests include both appearances, phone/tablet/rectangular slots, corner stones, shadow containment, zero compact depth and equal Light/Dark placement. `SurroundUITests/testChristmasKeepsakesBoardDepthKeepsMovesAligned` reuses the established depth gesture audit for A19/K10/T1 taps and drag-outside cancellation in both orientations and appearances. Compare native 7/13 pt compact panels with a retained pre-depth build; all compact rendering must remain solid. Refresh board-only picker previews when the board material changes.

Christmas Keepsakes uses authored cranberry cabochon and warm ivory glass artwork. Cranberry has a broad upper-left window reflection and transmitted red through its lower face. Ivory keeps a cream center, a clearer upper-left window highlight and a modest warm-gray lower-right shoulder. Both appearances share the source bitmaps before the appearance tint, without an additional gamma adjustment or procedural contour. `testChristmasKeepsakesGlassPreservesAuthoredColorsAndFootprints` checks exact source color/alpha, extent and cached image identity for both colors. Compare dense groups at logical phone size and larger cells, including marks and removed stones; the broad reflections must remain visible without washing out game marks. Use `dense-position` as well as `stone-groups` to inspect clustered ivory stones, and ensure their shoulder shading does not become a dark ring.

Christmas Keepsakes separates phone-size glass stones with a small centered inset and tighter, lighter cast/contact shadows. At a 20 pt cell, the nominal gap grows from 2 to 2.9 pt. Both colors share the spacing; compact solid stones keep their original footprints, and spacing returns to its original footprint and shadows reach their full-size profile by 32 pt. Use the opt-in `--surround-board-marker-export-groups stone-groups` for a dense black group, two one-point eyes, an empty corridor, white neighbors, marks and removed stones. `--surround-board-marker-sample glass-group` selects this on a native screen; `glass-group-artwork` forces artwork-only shading while retaining spacing/shadows. Both glass colors already use artwork-only shading, so these two samples match for this theme. Christmas alone opts into a stronger ivory contact shadow (0.48 opacity at phone size, easing to 0.60 by a 32 pt cell); its ellipse, blur, offset and broader cast are unchanged. Cranberry retains its prior contact, and removed stones still cast no shadow. Check the lower ivory edge at logical phone size without darkening its cream face or joining neighboring shadows. `testChristmasKeepsakesIvoryContactPreservesOtherStoneShadows` covers the explicit opt-in, unchanged cranberry policy, compact suppression and continuous size response. For a material comparison, retain exports from both builds and present them at matching logical point sizes: enlarged 3× images can overstate a small highlight's visibility. Requested export sizes define board slots; use the manifest's fitted cell size when labeling comparisons, since board depth can reduce it. Inspect Light/Dark at phone and tablet cell sizes. Focused tests check real theme resource loading, unchanged marker centers, spacing continuity, compact/large footprints and authored color/alpha preservation.

The Debug-only offline marker gallery launches with `--surround-ui-testing --surround-board-marker-audit 20`. Combine it with the theme and appearance arguments above. Use `--surround-board-marker-panel core-1` to show one export panel on the device, or `--surround-board-marker-sample variation-empty` for one board. These selectors preserve the device's native display scale; oversized boards should be checked on an iPad rather than scaled to fit a phone.

`--surround-ui-testing --surround-board-marker-export` renders the same board views with SwiftUI `ImageRenderer`, covering every supported theme/appearance at 2× and 3× and cell sizes 7, 10, 13, 14, 17, 20, 24, 30, 40 and 64 pt. The samples include both stone colors, empty and removed points, all artwork variants, last/pending/undo indicators, chat highlights, legal/illegal/removal crosshairs, removal/restore marks, scoring/estimates/dame, all annotation shapes, one-to-three-digit labels, overlaps, corners and coordinate labels. Filter a run with comma-separated values:

```text
--surround-board-marker-export-sizes 13,14,20,40
--surround-board-marker-export-scales 2,3
--surround-board-marker-export-themes standard,nebulaPearl,rakedGarden,surroundStudio,feltMeadow,nightGarden,christmasKeepsakes
--surround-board-marker-export-groups core,interaction,estimate,labels,overlap,edges,variants,widget
```

Exports live in the app's `Documents/BoardMarkerAudit/` directory. Each export deletes the previous run folders before it starts, so copy a run out of the app container to keep it. `progress.json` reports completion or failure; `manifest.json` records the exact samples, requested and pixel-aligned cell sizes, appearance, scale, artwork variants, PNG dimensions and run folder. Schema 2 adds `sampleGeometries`: each sample's inset face bounds, actual cell size and depth. Use these for mixed panels; the panel's `actualCellSize` represents its first sample. Keep the manifest with the PNGs. Inspect native phone and tablet screenshots as well: offscreen fixtures exercise drawing, not gesture behavior, every continuous board size, or the system's final widget compositing. At thumbnail sizes, long labels cannot retain full-size legibility within one intersection.

Opt in to `--surround-board-marker-export-groups board-sizes` for 9×9, 13×13, 19×19, 25×25, 9×19 and 19×9 boards, each with coordinates on/off. Each of these panels contains one board with corner stones, a centered last-move stone and marks on white/empty points. The group also draws boards one or two lines across, which OGS allows: 9×1, 1×9, 2×2 and 1×1, again with coordinates on/off. Each has a black last-move stone at its middle point (on 2×2, the corner opposite the white stone) and, except on 1×1, a white stone at the first point. These boards have no lines inside their outline. On a board one line wide or tall the outline is that line, at full strength on every theme, and 1×1 shows no line. Use sizes `13,14,40` to compare compact, threshold and large detailed rendering. These samples are excluded from the default gallery/export; `--surround-board-marker-sample board-19x9-coordinates` selects one on screen. The separate `dense-position` group (sample `dense-19x19`) is a near-full synthetic 19×19 material stress fixture with clustered stones, gaps, a last-move marker and labels. It draws directly from an isolated board model and is not a legal game or a gameplay test. Schema 3 adds explicit `boardWidth` and `boardHeight` and retains `boardSize` for square samples. The manifest's actual cell size remains authoritative.

Felt Meadow's padded cells, recessed seams, running stitches and textile rim follow the existing grid and face bounds without changing tap coordinates. `SurroundThemeTests` covers all width/height combinations from 2 through 25, normalized resize geometry and the 14 pt detail cutoff. Native phone/iPad/Duo artboard audits above check the shared rendering in Play, Analyze, Chat, Zen and scoring layouts; inspect their screenshots as well as their geometry assertions.

`SurroundThemeTests` checks compact-board contrast, status/score casing, marker proportions and artwork centering. `BoardPositionTests` checks annotation/automatic-indicator priority and restoration after transient pending/undo states. These complement visual inspection; palette contrast alone does not test detailed reflections or pixel rasterization.

Studio and Nebula fit their board face, softly rounded lower edge, and shadow fade inside the existing board slot. `SurroundThemeTests` also checks containment of the slab plus three blur radii and the shadow offset, and the continuous 14 pt cutoff, including rectangular boards and coordinate gutters. `SurroundUITests/testThemedBoardDepthKeepsMovesAligned` exercises corner/center taps, Previous and drag cancellation in Nebula and Studio day/night, in portrait and landscape on phone and tablet. Its captures complement the marker gallery: Game Detail clips its board slot, so external shadows or edges can look correct in an unclipped gallery while disappearing in the game.

The slot keeps its frame, but clocks, player chips, action rows and panels that line up with the board follow the board as drawn: its face and the sidewall below, from `BoardDepthPlacement`, which takes BoardView's own inputs. Gaps to the board are still measured from the slot. The board-depth cases in `GameDetailLayoutTests` check the iPad, phone landscape, Duo and Book layouts with Studio's depth, the row heights reserved at the drawn width, and that flat themes keep their frames. Home's Large tiles and Public games' cards lay out their players' rows the same way, with `BoardColumnLayout`; `SurroundThemeTests/testBoardColumnRowsMeetTheDrawnBoard` checks its column. The Debug layout diagnostic (`game.layout.geometry`) reports `drawnBoard` beside `board`, so a UI test that pins a position against the board's edge can follow the drawn edge, as the Duo Zen action-line checks do. To compare by eye, run the Studio and Frost & Pine artboard audits above (and `GameDetailIPadArtboardAuditTests/testNebulaPearlThemeOrientations`) and check that chip edges meet the face's straight edges.

`ArtboardPhoneAuditTests/testSurroundStudioThemeControlStates` captures sudden-death clock text and disconnected scoring with a disabled Accept button. Inspect urgency text against tinted controls and the disabled action alongside the enabled scoring audit.

`ArtboardPhoneAuditTests/testSurroundStudioThemePanelTransitions` and `GameDetailIPadArtboardAuditTests/testSurroundStudioThemePanelTransitions` keep one Studio game open while toggling Play → Chat → Play → Analyze → Play in each orientation. They check panel visibility and board continuity and retain ten captures per device. Compare the decorations across each sequence: their size and position must remain fixed while panels pass over the background artwork.

`GameDetailIPadArtboardAuditTests/testSurroundStudioThemeNarrowWindow` additionally resizes the real iPad window to the design's 375 × 548 minimum and checks its native dimensions. The next iPad audit restores the full window before opening its fixture.

`--surround-game-detail-socket-down` (Debug, same compatibility-mode requirement) opens the design fixture with the WebSocket status `.reconnecting` and ticks the design game's clock locally each second, as the service's timer can while disconnected. Unlike other captures, such a launch gets the window's connection source, so the game says its status as a person sees it. The connection tests use it to check where a game says it: the running clock's Reconnecting… mark, the title slot's capsule where no clock is in play, the relabelled action where the layout has no title slot, and that every clock keeps the value from the disconnect.

`--surround-ui-hides-rank` (Debug, offline UI testing only) starts the isolated UI-test preferences suite with **Hide ranks and ratings** on; it never changes a signed-in app's preferences. `testHiddenRanksAndRatings` uses it on iPhone and, with `TEST_RUNNER_SURROUND_EXPECT_CLOSED_DUO_LANDSCAPE=1`, on Duo Closed landscape. `testLocalizedClockFit` accepts `TEST_RUNNER_SURROUND_HIDES_RANK=1` and `TEST_RUNNER_SURROUND_FIT_ZEN=1`; on Duo Closed landscape it also checks that no column card line truncates and that the column chips drop their rank line exactly when the cards grow for a wrapped line.

`--surround-activity-hidden-log` (Debug; any run, including on a device) logs each settled change to the window-level signal that hides Activity's bar: for each tab, the Game Detail, the game's page still without it (`unloadedGame`) or the conversation on top of its stack. Each change is one `ACTIVITY-HIDDEN #<n>` line that lists `<tab>=<place>` for every tab it hides, or `none`. Stream them with `xcrun simctl spawn <UDID> log stream --predicate 'subsystem == "com.honganhkhoa.Surround" AND category == "ActivityHidden"'`, or read them in Console on a device.

Two Debug flags reach the window's Activity hosts through their policy, `ActivityHostPolicy`, in any run, with or without `--surround-ui-testing`: `--surround-notices-force-custom-bar` replaces any floating bar with the custom bar, in every container, and `--surround-notices-tab-bar-minimize automatic|never|on-scroll-down|on-scroll-up|on-scroll-down-after-launch` sets the iPhone tab bar's minimize behavior from iOS 26. A malformed value stops the launch. The hosts log under the `NoticesHostProbe` category: stream it with `xcrun simctl spawn <UDID> log stream --predicate 'subsystem == "com.honganhkhoa.Surround" AND category == "NoticesHostProbe"'`, or read it in Console on a device. The UIKit containers' accessory logs there in every Debug run: each set and clear with its reason and the records it read (the requested tab bar, the window, the drawer, the keyboard, the registry and the content, and on iPad the sidebar record and a game asked for), the drawer's and the keyboard's changes, the container's traits, and the accessory's frame and the Duo's fold after each layout. The iPad container adds each sidebar transition (`ipad.sidebar`: its start, its animation and its completion), the sidebar record and its copy, each game a tab's stack asks for (`ipad.gameAskedFor`), its closed-baseline samples (`ipad.baseline`), the Now section's rows for the window (`now.rows`) and keyboard focus moving into or out of the section (`now.focus`), since XCTest's keys don't hold focus there and a person checks Tab with a real keyboard; on the Mac, each check that the Now section is the sidebar's bottom bar (`mac.now`: installed, kept or not found, and why) and each use of View > Activity (`mac.activityCommand`); with `--surround-activity-hidden-log`, each Game Detail board's window frame from its first layout (`board.frame`, one key per screen). Journeys launched through `SurroundJourneyUITestCase.launchApp`, and every App Store capture except `11-messages`, append the flags in `TEST_RUNNER_SURROUND_UI_NOTICES_HOST_PROBE`, split on whitespace. Tests that build their own launch, such as `GameDetailDuoArtboardAuditTests` and `CompatibilityScreenshotTests`, ignore it. Without the variable, every launch is unchanged.

`--surround-connection-status-probe` (Debug; the normal app root only, so not with `--surround-ui-testing`) shows each window's connection status from its real socket and the device's network path in a yellow caption at the top of the window, retries when the caption is tapped while it offers Retry, and logs each status and announcement under subsystem `com.honganhkhoa.Surround`, category `ConnectionStatusProbe`.

`--surround-announcer-diagnostics` (Debug; any run, including on a device) logs each VoiceOver announcement or haptic request with its key, its outcome (`posted`, `duplicate`, `notFrontmost`, `noWindowInFront` or `windowClosed`) and short window IDs, each window's activation report, and each change of a window's active appearance (the focused window on Mac, and on iPad in Stage Manager and Windowed Apps), under subsystem `com.honganhkhoa.Surround`, category `AppAnnouncer`, never the spoken text.

Keep the result bundle and exported screenshot attachments with each visual review. Device geometry, native safe areas, and move-tree styling can differ intentionally from a drawing; document those separately from fixture data.

## iOS 18 and iOS 26 screenshot comparison

The compatibility screenshot runner compares the minimum and current system rendering without changing the exact-ten App Store screenshot contract. It uses deterministic offline fixtures, en-US, system-light/full-color appearance, a pinned 9:41 status bar, and matching simulator hardware:

- iPhone 16 Pro Max in portrait on iOS 18.0 and iOS 26.0;
- iPad Pro 13-inch (M4) in landscape on iPadOS 18.0 and iPadOS 26.0; and
- the existing full-capacity small, medium, and large home-screen widgets on both device families;
- one-game small plus one- and three-game large adaptive-layout regressions on both device families; and
- one-, four-, and six-game extra-large widgets on iPad.

Run the complete 72-pair matrix from the repository root:

```sh
.github/ci-tools/capture-ios-version-comparison.sh \
  --output .build/iOS18-vs-iOS26-route-comparison
```

The output path must not already exist. The gitignored artifact contains:

- `originals/ios-18/<iphone|ipad>/` and `originals/ios-26/<iphone|ipad>/`, holding 144 full-resolution captures;
- `comparisons/<iphone|ipad>/`, holding 72 labelled, lossless side-by-side PNGs;
- `comparison.md`, a responsive `index.html`, and `run-metadata.json`; and
- `runs/<ios-18|ios-26>/`, retaining each run's result bundles, logs, and attachment manifests.

The metadata records the source fingerprint, Xcode version, runtime and device identities, locale, system appearance, verified full-color widget rendering mode, orientation, pixel dimensions, scene manifest, and widget family.

The runner requires Xcode 26 or newer, installed iOS 18.0 and iOS 26.0 simulator runtimes, matching simulator device types, `jq`, Swift, and `sips`. For each OS run, it creates fresh temporary simulators from the exact required device-type and runtime identifiers. It also verifies that the Surround app and UI-test runner are absent before testing, so old preferences, app data, and Home Screen placement cannot contaminate the captures. The temporary simulators are shut down and deleted during teardown, including after a failed capture. Each simulator boot has a three-minute bound and one clean retry so a wedged CoreSimulator display service fails deterministically instead of hanging the capture indefinitely.

Each per-OS run selects all three tests in the `CompatibilityScreenshots` test plan: the stable route/widget matrix, the adaptive widget regressions, and physical SpringBoard tap coverage. The tap test checks linked board and timer regions plus genuine grid-gap, outer-padding, and rail background. It produces no screenshot attachments. Before accepting any widget capture, the harness samples every expected board region and rejects a visually uniform board, which catches blank or solid-color rendering while keeping the screenshot artifact contract deterministic.

To run this widget coverage once on one installed runtime without producing the cross-version comparison, use the checked-in per-runtime command:

```sh
output_path=".build/CompatibilityWidgets-iOS26-$(date +%Y%m%d-%H%M%S)"
.github/ci-tools/capture-compatibility-screenshots.sh --output "$output_path" --runtime 26.0
```

These SpringBoard tests remain explicitly skipped by the normal `Surround` scheme, so the regular iPad UI lanes do not inherit their simulator setup cost. The dedicated compatibility test plan and runner are their supported entry point.

It rejects a changed source tree between captures, missing or duplicate scenes, mismatched dimensions, incorrect orientation, alpha channels, and widget screenshots whose frame geometry does not match the requested family. Review `index.html` for clipping, overlap, missing controls, unreadable content, broken navigation, and incorrect adaptive or widget layout; the images are intentionally not required to be pixel-identical across OS versions. The runner removes each isolated widget before adding the next family.

## Mac desktop layout screenshot capture

The shared `DesktopLayoutScreenshots` scheme and test plan capture a deterministic desktop layout matrix from a signed local Mac Catalyst session. Run it from an administrator account on an unlocked Mac UI session. When macOS asks to **Enable UI Automation**, authenticate locally before the prompt times out, then rerun the command if needed:

```sh
desktop_layout_output=".build/DesktopLayoutScreenshots-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$desktop_layout_output"
xcodebuild test \
  -scheme DesktopLayoutScreenshots \
  -project Surround.xcodeproj \
  -testPlan DesktopLayoutScreenshots \
  -configuration Debug \
  -destination 'platform=macOS,variant=Mac Catalyst,name=My Mac' \
  -resultBundlePath "$desktop_layout_output/DesktopLayoutScreenshots.xcresult"
xcrun xcresulttool export attachments \
  --path "$desktop_layout_output/DesktopLayoutScreenshots.xcresult" \
  --output-path "$desktop_layout_output/attachments"
```

The four fixed profiles use logical UIKit root-content sizes of `900x600` (narrow), `1200x760` (default), `1440x760` (wide), and `1000x900` (tall). The test captures Home, Public Games, Messages, Profile, the browser, and the active game at each size. Eight more Home captures at `1200x760` cover the Now section with nothing waiting, a live turn, low time, a challenge, a search, several items, and two offline states. These use the Activity fixtures with their clock frozen. It opens Settings and About Surround from the app menu and captures each window once at its own size. Home and the active game also run in native full screen. That produces 36 screenshots. Window attachments include the Mac title bar, so their total raster dimensions are larger than the requested content size.

The desktop Profile check combines `--surround-profile-content` with
`--surround-compatibility-screenshots --surround-compatibility-scene home`.
The Home fixture supplies the finished games. Check for ratings and game
68301601 before capturing Profile. In the active game the participant sees
the opponent and rank in the window title, including in Zen mode.

The plan also runs a focused sizing contract without adding an attachment. Once Home is ready, it uses **File > New Window** and checks the new scene while the original window stays open. The Debug geometry override is disabled for both windows. The contract requires the SwiftUI root to settle at exactly `1200x760`, while `UIWindow.bounds`, `UIWindowScene.effectiveGeometry.systemFrame`, and XCTest's outer application-window frame must report the same settled outer size. The test then requests `800x500` and requires the usable root content to clamp to exactly `900x600`.

Every launch uses the Debug-only offline fixture root, rejecting HTTP transport, and a no-op WebSocket, so the captures never contact OGS. The browser capture is intentionally the offline placeholder rather than live `WKWebView` content; verify the production browser separately during manual review. A passing run proves capture completeness, stable requested geometry and restoration, the fresh-window and minimum-size contracts, and the expected scene-specific window titles. It does not certify visual quality: review the exported images for clipping, excessive whitespace, weak hierarchy, and poor adaptive layout. Keep the result bundle and exported screenshot attachments together under the timestamped gitignored `.build/DesktopLayoutScreenshots-*` directory.

### Native Mac listing pilot

An opt-in test captures five offline windows for the listing. Each window
is 1280 × 800 pt including its toolbar. The exported PNG keeps the native
1× or 2× resolution and uses white behind the rounded window corners. Keep
the app on one display with room for the full window for the entire test.

Run one screenshot configuration at a time. For example, the App Store
locale `ja` uses `ja-JP` from
[`app-store-release-locales.json`](.github/ci-tools/app-store-release-locales.json).

```sh
pilot=".build/MacListing-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$pilot"
TEST_RUNNER_SURROUND_MAC_LISTING_LOCALE=ja-JP xcodebuild test \
  -project Surround.xcodeproj -scheme Surround -configuration Debug \
  -destination 'platform=macOS,variant=Mac Catalyst,name=My Mac' \
  -parallel-testing-enabled NO \
  -only-testing:SurroundUITests/CompatibilityScreenshotTests/testMacNativeListingScreenshots \
  -resultBundlePath "$pilot/ja-JP.xcresult"
python3 .github/ci-tools/export-mac-screenshots.py \
  --result-bundle "$pilot/ja-JP.xcresult" --locale ja \
  --screenshots-root "$pilot/screenshots"
```

Review Home, the active game, Analysis, Public Games and Messages for
clipping, language, fixture data and unwanted popovers. The exporter
keeps the original attachments and records their hashes in `source.json`.
Each language needs a new result bundle and a fresh locale folder. Use
the [offline Mac screenshot review](.github/ci-tools/AppStoreConnectTool/README.md#offline-mac-screenshot-review)
with the same screenshots root before using these files for a release.

## Signed local Mac Catalyst UI tests

Mac Catalyst UI automation needs a signed build, an administrator account, an unlocked Mac UI session, and local authentication when macOS asks to **Enable UI Automation**. The authorization is cached for eight hours. Select the **Surround** scheme and **My Mac (Mac Catalyst)** in Xcode, then run `SurroundUITests`, or use:

```sh
xcodebuild test \
  -scheme Surround \
  -project Surround.xcodeproj \
  -configuration Debug \
  -destination 'platform=macOS,variant=Mac Catalyst,name=My Mac' \
  -only-testing:SurroundUITests
```

`-only-testing` selects which tests run, not which targets build, so this command also compiles `SurroundTests`; both test targets therefore need the Catalyst deployment-target override described under [Deployment target validation](#deployment-target-validation).

Hosted CI builds the Catalyst app and widget and runs the unit tests.
Run the deterministic Catalyst UI journeys locally on an unlocked Mac.
Quit any personal session of the same bundle before using Xcode UI
automation. XCTest may terminate and relaunch that bundle.

For a focused check of the Mac Home toolbar, replace the last argument above with these selectors.

```sh
-only-testing:SurroundUITests/SurroundUITests/testMacHomeLayoutAndThemes \
-only-testing:SurroundUITests/SurroundUITests/testMacHomeThemeTrialReturnsToHome \
-only-testing:SurroundUITests/SurroundUITests/testMacHomeNewGameAndPreferredSettings \
-only-testing:SurroundUITests/SurroundUITests/testPreferredSettingsMenuStartsFromSavedSetups
```

For challenge cards on Home and in New Game, run these offline journeys on iPad and iPhone. On Mac replace the last test with `-only-testing:SurroundUITests/ProfileUITests/testMacRengoPlayerNameOpensProfileWithoutTeamActions`.

```sh
-only-testing:SurroundUITests/ActivityListUITests/testHomeChallengeActionsFollowTheConnectionWhileTheProfileStaysAvailable \
-only-testing:SurroundUITests/ActivityListUITests/testHomeAcceptExplainsAnUnconfirmedReplyAndWaitsForAnExplicitRetry \
-only-testing:SurroundUITests/ActivityListUITests/testHomeAcceptStaysOnHomeForACorrespondenceInvitation \
-only-testing:SurroundUITests/ActivityListUITests/testRengoOrganizerAssignsAndUnassignsWithoutStartingAGame \
-only-testing:SurroundUITests/ProfileUITests/testChallengeIdentityOpensProfileWithoutAccepting \
-only-testing:SurroundUITests/ProfileUITests/testRengoPlayerMenuOpensProfileForNonOrganizer
```

- Home offers the profile while offline. Accept and Reject are disabled
  and read Reconnecting… until the window reconnects.
- The lost-reply fixture fails once. Acknowledge the warning. Only the
  second explicit Accept opens the live game. A correspondence invitation
  adds the game to Home and leaves Home visible.
- With VoiceOver, check that Accept and Join identify the right player,
  board and clock. On Mac, compare the tooltip with the spoken value. The
  profile entries must work independently of the challenge actions.
- On Mac, a visitor clicks a player's name to open their profile. Only an organizer gets team assignment menus.
  Back returns to the same category without joining the challenge.
- In the organizer fixture, move AmberKite to Black. Start becomes
  available when the third assigned player appears. Open the same menu
  again. It offers White and Unassign. Unassign the player and verify
  that Start is disabled again, leaving the game unstarted.
- `OGSServiceEventTests` uses URLProtocol to delay an assignment while
  a second window tries to start or cancel the game. It also checks
  roster updates arriving before the HTTP reply, a player joining,
  challenge removal, a closed card and a new sign-in.
- `AppRouteTests` and `ActivityResultsTests` cover the original window
  closing, a new game or sheet taking its place, and a local edit made
  while an accepted game loads. Accept two games in the same window
  and deliver their replies in reverse order. The second choice must
  stay in front even if its board is loading or a moderator message
  covers the window. A later pick in Public Games keeps focus.

`ChallengeBehaviorTests` covers the information attached to each action.
`OGSServiceEventTests` checks both formats of the seek graph, the removal
of stale offers and the order of live and correspondence games within
each category. `OGSServiceIsolationTests` checks that a failed request
releases its control and a reply from an earlier sign-in cannot open a game.
`StackRouterTests` checks that a confirmation can dismiss only the form
that sent the request.

A Rengo organizer can manage a game without a place on either team.
`testSeekGraphKeepsAHostedGameWithoutTeamMembershipUntilItEnds` covers
the send, loss of the connection, a fresh listing and the start of the
game. `testSeekGraphReplacementsKeepOnlyCurrentChallengeRoles` also
checks that a host on a team counts once and that changing roles removes
the old actions.

For the shared form, run these selectors on iPad and iPhone.

```sh
-only-testing:SurroundUITests/SurroundUITests/testAdvancedTimePreservesPeriodsAndShowsTheEstimatedBoardSpeed \
-only-testing:SurroundUITests/SurroundUITests/testCustomGameKeepsColorAndKomiWhenReturningFromAdvancedRules \
-only-testing:SurroundUITests/SurroundUITests/testPreferredSettingEditorRetainsRulesAcrossNavigation \
-only-testing:SurroundUITests/SurroundUITests/testPreferredSettingRemovalAsksFirstAndKeepsUnconfirmedSettings \
-only-testing:SurroundUITests/SurroundUITests/testQuickMatchCorrespondenceAllowsAnotherSearch
```

- Add a Japanese Byo-Yomi period, choose Fischer and switch back.
  The new count should survive. Switch to Blitz and choose Fischer on
  the 19×19 board. The estimate should say live. On returning to
  Byo-Yomi the estimate should disappear.
- Choose Random and then White in an unranked game. Change komi by half a
  point in Advanced Rules. Go back and reopen the page. White and the new
  komi should persist. Restoring standard komi hides the stepper.
- Edit the first saved setup and choose AGA rules. The offline fixture
  cannot confirm a save. Dismiss the error and check that AGA is still
  selected and Save is available again.
- Cancel removal of the first setup. Confirm a second attempt and dismiss
  the offline error. Both setups must remain available.
- In landscape on a short phone, tap a second board size once. The size
  and speed choices should be side by side, below the search summary.

`ChallengeTests/testOutgoingClockSteppersCannotEditTheNewSystem`
holds on to an old stepper binding while switching from Japanese to
Canadian Byo-Yomi. A late change to the shared period length must
leave both saved values intact.

`SurroundTests/OGSServiceIsolationTests` uses an injected socket to
exercise concurrent edits, reconnects, stale responses, account changes
and preservation of web settings when another entry changes.

The layout journey checks that visiting All Themes clears the badge, switches to List, opens a game and returns to Home. One drag must take the window from `1200x760` to `900x600`. The Debug window positioner sets the launch size, then leaves live resizes to the user. The journey checks that the Home heading and actions stay in the window’s title bar after navigation, switching between List and Boards, and a second resize cycle. Its screenshots show both layouts in Dark Mode and the theme browser.

The theme trial starts at `900x600`, selects Surround Studio and Classic by clicking their previews, then scrolls between the tiles to reach Frost & Pine. It tries the locked theme in a demo game, returns to Home and reopens the browser to check the saved selection. The New Game journey opens and closes the composer at 900 × 600, quits, then repeats the clicks at 1200 × 760. It also opens the Preferred Settings editor from the arrow in the title bar. The saved setup journey opens the opponent picker.

For a focused check of Mac menus and Settings, use these selectors.

```sh
-only-testing:SurroundUITests/SurroundUITests/testMacSettingsWindow \
-only-testing:SurroundUITests/SurroundUITests/testMacRankSettingUpdatesHomeAndAnOpenGame \
-only-testing:SurroundUITests/SurroundUITests/testMacSettingsThemeTrialAndReopen \
-only-testing:SurroundUITests/SurroundUITests/testMacSettingsCanOpenADemoAfterTheLastMainWindowCloses \
-only-testing:SurroundUITests/SurroundUITests/testMacReopeningSettingsReturnsTheDemoToTheRequestingWindow \
-only-testing:SurroundUITests/SurroundUITests/testTopLevelNavigation
```

The first journey opens Settings twice with ⌘, and checks that a single window keeps its selected tab. It visits all five tabs, opens and dismisses All Themes, and starts a demo game in the main window from Gameplay. The result bundle includes window screenshots of Appearance and Gameplay. The second journey tries a locked theme in the demo, closes and reopens Settings, and verifies the saved theme is unchanged. The third opens Settings from two main windows and checks that the demo goes back to the second one. The last checks the sidebar, app, File, View and Help menus and opens the local credits and shortcut guide without following external links.

These Mac Settings checks simulate notification permission for a supporter. They leave the Mac's notification preferences unchanged. Denying permission leaves the switch off and offers a link to System Settings. Granting permission lets the player choose individual events. Turning notifications off, switching tabs and turning them back on preserves the choice for My turn.

```sh
-only-testing:SurroundUITests/SurroundUITests/testMacDeniedNotificationPermissionLeavesTheSwitchOff \
-only-testing:SurroundUITests/SurroundUITests/testMacNotificationChoicesSurviveTurningNotificationsOffAndBackOn
```

The Mac game and form checks also run offline.

```sh
-only-testing:SurroundUITests/SurroundUITests/testMacGameLayoutMovesPanelsAndRemembersPositions \
-only-testing:SurroundUITests/SurroundUITests/testMacDraggingPanelTitlesKeepsTheBoardAndOtherPanelOpen \
-only-testing:SurroundUITests/SurroundUITests/testMacViewMenuNamesPlaybackWhenAnalysisIsDisabled \
-only-testing:SurroundUITests/SurroundUITests/testMacChatVariationOpensInAnalysisOnlyOnRequest \
-only-testing:SurroundUITests/SurroundUITests/testMacNewGameUsesNativeSelectionsAndKeepsSearchActionsSeparate \
-only-testing:SurroundUITests/SurroundUITests/testMacNewGameFitsTranslatedGameAndSpeedChoices \
-only-testing:SurroundUITests/SurroundUITests/testMacPublicGamesLaunchesWithIncreasedContrast \
-only-testing:SurroundUITests/SurroundUITests/testMacPanelDirectionsAndChatUseFrenchLabels \
-only-testing:SurroundUITests/SurroundUITests/testMacStoreMenuKeepsOneFooterAcrossPages \
-only-testing:SurroundUITests/SurroundUITests/testMacLiveClockPrecedesTheLapsedThemeAndItsPurchaseOptions \
-only-testing:SurroundUITests/SurroundUITests/testMacOwnedThemeShowsTheActualSavedChoice \
-only-testing:SurroundUITests/SurroundUITests/testMacDemoTravelsWithItsBoardAndReturnsToHome \
-only-testing:SurroundUITests/ActivityConversationUITests/testMacMessageToolsStayInTheToolbarAndSearchKeepsTheDraft
```

The store journeys visit Themes and Support in both directions and check the controls in the footer. After a tier ends, Home keeps the live clock above the notice and opens the individual theme from it. An owned theme’s page shows the saved game theme even if a different one is selected. These offline checks never start a purchase or restore. The demo journey resizes a window with a stone waiting for Submit, then plays, undoes and clears the local board. In the game layout journey, opening Analysis along the bottom and swapping the panels must survive a resize. Reopening a game should remember the chosen panel positions.

The drag check starts from the panel heading. Releasing Chat over the center leaves the board alone. Dragging it to the left preserves an unsubmitted stone. Moving Analysis to the bottom and then to the occupied left side brings Chat to the right. Right-click a heading to choose a position without dragging. The Game Layout popover and View menu use the same positions.

The translation checks select a language on each launch. At the 900 × 600 pt
minimum, New Game should show the complete German challenge label and the
Brazilian Portuguese correspondence option. The Quick Match fixture includes
both activity indicators. With 9×9, 13×13 and 19×19 selected, all clock names
and the last line of the legend should fit above the footer before scrolling.
Check German, Brazilian Portuguese, Vietnamese and Thai. In French, the Chat
button must accommodate “Discussion” and choosing “Gauche” must move Chat to
the left of the board.

The Public Games check opens that tab directly with increased contrast and larger text in the test window. Refresh must stay visible and disabled while offline. This also exercises toolbar installation before any resize.

## Mac and iPad window checks

For an offline check of commands, pointer input and handoff, use these
selectors with the signed Mac command above.

```sh
-only-testing:SurroundUITests/SurroundUITests/testMacWindowShortcutsPreserveTheSelectedTabsAndCycleThroughTurns \
-only-testing:SurroundUITests/SurroundUITests/testMacToolbarShowsTheNextTurnWithoutTakingClockSpace \
-only-testing:SurroundUITests/SurroundUITests/testMacDirectGameLaunchKeepsEachToolbarButton \
-only-testing:SurroundUITests/SurroundUITests/testMacChatKeepsTheUnreadCountWhenOnlyItsIconFits \
-only-testing:SurroundUITests/SurroundUITests/testMacGameKeysRespectThePendingStoneAndChatFocus \
-only-testing:SurroundUITests/SurroundUITests/testOpeningALinkRevealsThePendingStoneOnAnotherTab \
-only-testing:SurroundUITests/SurroundUITests/testMacCoordinateEntryCanOnlyStageALegalStone \
-only-testing:SurroundUITests/SurroundUITests/testMacBoardReadingDescribesThePendingStoneAndReturnsToTheLivePoint \
-only-testing:SurroundUITests/SurroundUITests/testMacHoverShowsAndClearsTheGhostAtTheSamePointAfterResize \
-only-testing:SurroundUITests/SurroundUITests/testMacChatPointerReturnsToThePinnedPreview \
-only-testing:SurroundUITests/SurroundUITests/testMacChatUpdatesKeepAStagedStoneAndAPinnedVariation \
-only-testing:SurroundUITests/SurroundUITests/testMacMovesAnalysisOnlyWhenNoPendingStoneOrDraftWouldBeLost \
-only-testing:SurroundUITests/SurroundUITests/testMacNarrowGameWindowPreservesTheBoardAndLeavesHomeAlone \
-only-testing:SurroundUITests/SurroundUITests/testMacMovesTheLiveDemoWithItsTrialAndUnsubmittedStone \
-only-testing:SurroundUITests/SurroundUITests/testKeyboardExtendsAnAnalysisBranchWithoutStagingALiveStone \
-only-testing:SurroundUITests/SurroundUITests/testKeyboardMarksAndClearsTheLastStoneInAnalysis \
-only-testing:SurroundUITests/SurroundUITests/testScoringCoordinatesReviewEveryPointAndOnlySendAnExplicitEdit \
-only-testing:SurroundUITests/SurroundUITests/testDemoKeyboardPreviewsOnlyLegalStonesAndAwaitsSubmit \
-only-testing:SurroundUITests/SurroundUITests/testMacDeniedNotificationPermissionLeavesTheSwitchOff \
-only-testing:SurroundUITests/SurroundUITests/testMacNewWindowStartsAtHomeAndLeavesTheOtherGameAlone \
-only-testing:SurroundUITests/SurroundUITests/testMacReplayingTheMainBookmarkRestoresPanelsButKeepsChatDraftsPrivate \
-only-testing:SurroundUITests/SurroundUITests/testMacDroppingAGameOpensTheSourceAndFileCanKeepACopy \
-only-testing:SurroundUITests/SurroundUITests/testMacGameLinksFocusAnExistingStudyAndReleaseClosedWindows \
-only-testing:SurroundUITests/ProfileUITests/testMacBackAndProfileGamePicksStayWithTheirGameWindow \
-only-testing:SurroundUITests/ProfileUITests/testMacSettingsHistoryKeepsTheOriginalGameAndReusesItsOwnWindow \
-only-testing:SurroundUITests/ActivityBarUITests/testTheMacsGameActivityPopoverTracksItsToolbarItem \
-only-testing:SurroundUITests/ActivityBarUITests/testMacLiveGameMenusKeepNowAndActivityInTheirWindow \
-only-testing:SurroundUITests/ActivityConversationUITests/testMacMessageToolsStayInTheToolbarAndSearchKeepsTheDraft \
-only-testing:SurroundUITests/ActivityConversationUITests/testMacActivityConversationFitsItsHeadingAndBothActionsBesideBack \
-only-testing:SurroundUITests/SurroundUITests/testMacOpenGameLinkValidatesTheHostBeforeNavigating
```

On an empty Home tab, opening a game link should use the current window.
Open another link while you’re studying a different board. The original
window should keep the study. On iPad, use the arrow keys in the link
editor while Analysis is active in a separate window. The caret should
move and the board should stay in place. In a challenge opened from
that window, Back from Rules should return to the unfinished challenge.

The Mac hover test checks the same point before and after a window resize.
`BoardPositionTests.testBoardPressMustFinishOnItsOriginalGridAndPosition`
covers a change *during* a press, including a return to the original size.
On a simulator, `testAnalyzeBoardQuickTaps` and `testAnalyzeBoardDragOutsideCancels`
cover a quick release and a drag off the board.

On the plain offline fixture, add `--surround-ui-incoming-game-chat` to
enable Receive Game Chat in the Superchat (Debug) menu. Control-Option-
Command-G delivers a variation, then a reply. The pointer test checks
that hovering leaves a staged stone and its Escape key available, and
that the reply leaves a pinned variation on the board.

The replay journey keeps a copy of the first window's encoded bookmark
in memory for the second to read through the normal restoration code.
It tests the destination and panels without writing to the user's saved
window. The regular New Window journey starts the second window at Home.

For a separate **Mac quit and relaunch** check, use a Debug fixture build
with a separate bundle identifier and window restoration enabled. Launch
the same build twice with these arguments and a normal Quit in between.

```text
--surround-ui-testing --surround-home-states --surround-ui-restore-windows
```

Start with an isolated build that has no saved windows. On the first launch
and again with **File > New Window**, check that Home has `1200x760` points
of usable content. At the standard 52 pt toolbar height, both outer windows
measure `1200x812`. The desktop sizing test above checks the second path.
This launch mode leaves the first window and later resizes to the system.
Close the new window and resize the original to a distinct size.

Open a game on Home, show Analysis and Chat, and type an unsent draft.
Open another game in its own window. Leave both windows open at Quit.
On relaunch, compare each window's game, panels and frame. The chat field
should be empty and no pending move should return. If the system starts
a fresh session, record that outcome separately from an incorrect route
in a reopened session. The fixture uses a separate bookmark key and lets
the system manage the windows. Omit the restore flag to return to the
usual single-window setup. Screenshot and replay runs ignore the flag.

`testMacOfflineRelaunchStartsWithOneWindowAtTheNewSize` checks the
ordinary offline setup. It quits with two main windows and requests
a different size on the next launch. `launchMac` waits for the content
size to settle before any commands can open additional windows. After
launch, live resizing stays under the test's control.

On a multiwindow iPad simulator, use the normal iPad destination and these
selectors. Repeat in a resizable window. The multiwindow journey needs a
device and multitasking mode that can create a second scene.

```sh
-only-testing:SurroundUITests/SurroundUITests/testIPadKeyboardOpensAGameLinkAndReturnsToTheSameBoard \
-only-testing:SurroundUITests/SurroundUITests/testIPadDedicatedBoardYieldsArrowKeysToTheLinkEditor \
-only-testing:SurroundUITests/SurroundUITests/testIPadBackFromRulesKeepsTheDetachedChallenge \
-only-testing:SurroundUITests/SurroundUITests/testOpeningALinkRevealsThePendingStoneOnAnotherTab \
-only-testing:SurroundUITests/SurroundUITests/testIPadKeyboardStagesAndClearsACoordinate \
-only-testing:SurroundUITests/SurroundUITests/testIPadAnalysisKeysFollowTheBoardAndLeaveTheChatCaretAlone \
-only-testing:SurroundUITests/SurroundUITests/testAnalyzeControlBarNavigatesAndDeletesBranch \
-only-testing:SurroundUITests/SurroundUITests/testKeyboardExtendsAnAnalysisBranchWithoutStagingALiveStone \
-only-testing:SurroundUITests/SurroundUITests/testKeyboardMarksAndClearsTheLastStoneInAnalysis \
-only-testing:SurroundUITests/SurroundUITests/testScoringCoordinatesReviewEveryPointAndOnlySendAnExplicitEdit \
-only-testing:SurroundUITests/SurroundUITests/testDemoKeyboardPreviewsOnlyLegalStonesAndAwaitsSubmit \
-only-testing:SurroundUITests/SurroundUITests/testIPadGameShortcutsEnterAndLeaveZenInTheSelectedTab \
-only-testing:SurroundUITests/SurroundUITests/testIPadTurnShortcutsProtectAPendingStoneAcrossTabs \
-only-testing:SurroundUITests/SurroundUITests/testIPadDraggingAGameOpensTheSource \
-only-testing:SurroundUITests/SurroundUITests/testIPadGameRowOffersShareAndOpensADedicatedGame
```

In portrait, drag across the first two games in Your move. Move sideways
as the first board lifts so the gesture does not scroll Home. Check that
the first game opens when you drop it on the second board. Holding
still for longer opens the context menu. Check Copy Game Link and Share
there, then open the game in a separate window.

On both Mac and iPad, Command-L opens Enter Coordinate when it is the
player's turn. Type A19 and press Return to stage the stone. Command-L
must then be unavailable, and Escape must restore the live board.

With the stone tool selected in Analysis, enter A19 using Command-L.
The coordinate sheet should say Add to Analysis. The next sheet must
report A19 as occupied. Escape cancels the second entry. Check that the
arrow keys follow the new branch and that closing Analysis restores the
original board with no pending move. Playback must keep entry disabled.

Run the iPad check in both a tab and a separate game window. In Analysis,
press Left Arrow to step back, Command-Left to reach the initial position
and Command-Right to return to the live move. Command-Option-L focuses
Chat, replacing Analysis on iPad. In the chat field, type `ab`, press Left
Arrow and type `c`. Check for `acb` and an unchanged board. Close Chat with
Command-Option-C and press Left Arrow. The board stays live. Reopen
Analysis with Command-Option-A and press Left Arrow to step back one move.
On iPadOS 18, repeat with Home beside the game in Split View.
On Mac both panels can stay open. While typing, the arrow keys belong to
the field in either layout.

Choose Letters and enter J13, the last stone in the fixture. This places
label A. Adjust the board to row 13 to hear its label. Enter the same
point again to remove the label. No stone should move.

In the game-analysis scene, inspect each of the three moves numbered 43.
The main line and one variation both play Black at B7. The other
variation plays Black at C12. The spoken values and Mac tooltips must
distinguish all three. The selected variation ends with White at F17 on
move 46. Switching to the main line should show White at F8.

Mac journey tests read the board’s text through an extra accessibility
element in the offline fixture. Catalyst gives XCTest a numeric slider
value for the real adjustable board. Its spoken description is available
to VoiceOver. Launch without the board text probe for accessibility audits.

During scoring, Command-L opens a review for either player. The scoring
fixture gives White two marked stones at E2 and F2 and marks A1 as neutral.
A second plain Return leaves the review open. Escape cancels. On Mac,
Command-Return invokes Send Change from the review. This restores both
stones and leaves the neutral point alone. The offline socket
echoes the new set of marks locally so you can inspect it by reopening the
sheet. On a simulator, use the visible Cancel and Send Change buttons.

In the demo the first ten moves are already on the board. D4 is occupied.
Enter A19, review the stone, then press Command-Return to play move 11.
The Mac check enables automatic submission first. A typed coordinate still
waits for approval. Clicking K10 should then play White's reply immediately.

The iPad keyboard checks enter Zen with Control-Command-Z, leave it with
Escape and return to the same game after changing tabs. A stone
placed on Home must stay at A19 even if the player tries the previous
game shortcut in Public Games. Escape clears the stone and allows the
next game shortcut again.

On the iPad simulator, XCTest can report the named Return, Escape and
Control-Tab keys without delivering them to the app. Use a newline for
Return, including with Command held. In the demo, plain Return leaves A19
pending and Command-Return plays it. Reopen Enter Coordinate, stage A18,
tap K10 once to replace the preview and use Submit to play K10.

The other simulator journeys toggle Zen with Control-Command-Z, clear a
stone through More actions and open the first waiting correspondence
game through Active Games. Repeat the steps above with a hardware
keyboard or direct simulator key events.
Control-Tab should open that same game, and Control-Shift-Tab should go back.
After pressing Return on occupied D4, correct it to A19 without touching
the field again. The Mac and physical iPad journeys use the actual keys.

The dedicated game journey relaunches with a game window still open.
On iPadOS 18, closing Home first leaves the game on its own. Restoring a
Split View pair can otherwise start the app without XCTest’s launch
arguments. The test checks the new launch’s scene probe and Home game.
The fixture marks its own game scenes so it can dismiss an earlier one
after the main screen appears. Signed-in sessions use normal restoration.

Both sides of Split View can be active. Before pressing Command-W, tap
the offline scene probe in the intended pane. The Analysis restoration
check verifies the surviving study by its original session ID.

Check the following behaviors when reviewing a change to game windows.

| Exercise | Expected result |
| --- | --- |
| Open two games, then open the first again | One window per game. Its title identifies the game. Go commands that change games are disabled there. |
| Open the same game in a main and a dedicated window | During submission, both wait for that game. A refusal permits another try. If a reply is lost, the app refreshes the board without replaying the move. A second game stays usable. |
| Move a game with a selected analysis branch | The main stack goes back after the new board receives the selection, branch choices and annotations. Editing the study during the handoff keeps the original open. An existing game window keeps its own work. |
| Open the same scoring game twice and change a group in one window | Both wait for the edit. A confirmation for the previous score closes. A timeout lets either window refresh once, even after the sending window closes. A snapshot updates both boards without repeating the edit. |
| Enter an invalid point, an occupied point and a legal point | Only a legal coordinate stages a stone. Return leaves it pending even with automatic submission enabled. Escape clears it. A position change invalidates the sheet. |
| During scoring, press a group and release outside the grid or over another group | Only the group at release can change. Releasing outside, switching tools, resizing, leaving the scene or receiving a changed proposal cancels the edit. An empty intersection can still mark territory. |
| Hover a point, then a chat variation and leave each | A preview never submits a play or pins a variation. Any pinned preview returns after hover ends. |
| Type in Chat, then use the arrow keys | The insertion point moves and the board stays put. Pass, resignation, cancellation and score acceptance require confirmation. |
| Drop a game URL from a browser, then a line of selected text ending in a newline | Both reach the intended board. A different URL in a link’s label cannot override its target. File drops are ignored. `OGSGameLinkTests` checks that all reads start before the drop callback returns. |
| Drag or paste a second game while one is open | The new game opens separately when supported. Otherwise ask before replacing the board. Changing selection or account, closing the window, starting another drop or opening the link field cancels the read. A late reply leaves the new destination alone. |
| Stage a stone on Home or in a game opened from a profile, then follow a widget link | With multiple windows enabled, a link to the board at the top of another tab reveals it. A link to Home or to another game uses a different window. The stone stays pending. |
| Start a variation or annotate a position. Open a link for another game, then one for this board | The study stays in its original tab. A different game can open separately. Returning to the study keeps the selected branch and marks. |
| Annotate a Home position, open a profile over it and switch tabs | Both turn shortcuts stay disabled until the board is visible again. The annotation survives. |
| Start a challenge on Home. Edit it, open the opponent picker and switch tabs | Turn shortcuts stay disabled until the Home form closes. A challenge on a different tab stays there when you cycle turns. On a multi-window system, a Home widget link preserves the form and its values. When closing New Game, check that another window’s challenge list still updates. |
| Leave a demo stone pending, then switch tabs | Move Game to New Window is unavailable on an empty tab. Returning to the demo restores the command. The new demo window retains the trial and pending stone, and cannot move again. |
| Close the last main window while Mac Settings is open. Try a demo from Gameplay | A new main window presents the demo. Settings stays open. Turn shortcuts stay disabled for this Home demo, even from another tab. Back reveals Home and restores turn cycling. |
| Reopen the app with window restoration enabled | Restore the main destination for the matching account and each game’s panel mode. A pending notification takes priority. No online move is submitted or replayed. |

### Mac accessibility reports

To compare Home, Game, Analysis, Public Games and Messages at the minimum
window size, run the local Catalyst UI command with
`TEST_RUNNER_SURROUND_MAC_ACCESSIBILITY_REVIEW=report` and this selector.

```sh
-only-testing:SurroundUITests/CompatibilityScreenshotTests/testMacAccessibilityReview
```

Each scene gets two native window captures and a JSON audit per capture.
Compare light appearance with dark appearance at increased contrast and
Accessibility 3 text size. The fixture overrides traits on its own window
and checks that UIKit applied them. System preferences stay unchanged.
The board exposes its spoken value during this review. Other offline journeys
keep their machine-readable board values unless they explicitly request
`--surround-ui-read-board`. Review the issue descriptions, frames and
identifiers in the test result.
The audit can include system controls. A passing report run means the
captures and audits completed. Use `strict` to fail on any reported issue.
Check VoiceOver speech, keyboard traversal and reduced effects separately.

In New Game, use VoiceOver to adjust the correspondence game count. It
must stop at one on the way down. Open Custom and check that VoiceOver
offers a single adjustable field for each setting. Listen for the board
dimensions in intersections and clock values in time units.

- Start at 19×19 and decrease Height. Both dimensions should read 13.
  Increase Width and check that both return to 19. Turn off Ranked and
  choose Custom under Board size. Width and Height now change independently.
- Increase Handicap from None and decrease it again. Enable the rank
  restriction and adjust each rank by one. Custom komi changes in half points.
- Check all five clocks in Advanced time settings. With Japanese Byo-Yomi,
  increase 10 minutes to 12, then go back. Periods changes by one, while
  30 seconds per period steps down to 25. In Canadian Byo-Yomi, the number
  of stones per period changes by one. Return to Japanese Byo-Yomi and
  verify that the edits survived. Selecting the same option again also
  leaves its values alone.
- Pick Fischer and raise the starting time or increment above the maximum.
  The maximum must rise with it. Choose Blitz and its default Fischer clock
  on 19×19. The speed estimate should read live. Switch to Japanese Byo-Yomi
  to clear the estimate. Cancel without creating a challenge.

### System integration and release checks

The offline fixtures never request push access, buy a product or contact
OGS. They reset their preferences at launch. Unit tests cover restoration
records and routing. Check system-managed restoration with a signed
installation that retains its data.

- Use VoiceOver to read the board, adjust through rows, enter a point and
  review the pending stone. Repeat with Full Keyboard Access, Increase
  Contrast, Reduce Motion, Reduce Transparency and larger text. At minimum
  width verify both clocks, the turn indicator and each action. Compare
  portrait, landscape, full screen and an external display on iPad.
- With Reduce Motion, switch games, enter and leave Zen, and open a
  variation. Check that the app adds no movement to these changes.
  With Reduce Transparency, Themes has a solid background. Increase
  Contrast strengthens its edge and the controls beside the clocks.
  Differentiate Without Color adds a mark under each selected panel button.
- With two windows on the same account, close one and check the other
  still receives updates. Put all windows in the background, then bring
  both back. Expect one reconnect and one overview refresh. Only the
  focused game should speak a countdown. A visible live game must retain
  its own sleep prevention claim.
- The Mac shows pending activity through Now and Activity. Foreground
  delivery stays quiet on a main window or the matching game. With Settings,
  a different game or a dedicated demo in front, expect a silent banner.
  Only clicking it should navigate. A tap focuses the dedicated game window
  first. On a multiwindow system, it next looks for a main window already
  showing that game, leaving the front window's unrelated board alone.
  A matching board with a staged stone or local study can be uncovered
  behind another tab. Keep profiles and sheets over that board in place.
  Route other games to a main window that can take them without losing
  work. Open a new window if needed. Check the same protection with a
  widget link, including when Settings is the last Mac window.
- `AccountSessionTests` switches accounts while a game window is opening.
  Signing back into the same account before attachment must not revive
  the previous session’s board or close its source page. The pending
  window remains unique and a local demo can complete its own transfer.
- Start a private draft and scroll back in a conversation opened from a
  game window’s player profile. Navigate away and back to check that
  both survive. Sign out or switch accounts in a second window and then
  return to the first account. Each window should start with an empty
  composer and a fresh reading position.
- Check signed development and distribution push environments, cold
  and warm opens, denied permission, Dock correspondence counts and the
  macOS widget after a move, logout and account switch. Mac uses plain
  notifications. Rich content and service extensions are iOS-only.
- Open Notifications in Mac Settings from a production build. A new
  opt-in takes effect after permission is granted. Denial offers a path
  back to System Settings. Return to Surround after granting access,
  then verify the event switches. OGS Beta has no companion push service.
  The offline denial journey uses a fixture Supporter and
  `--surround-ui-deny-mac-notifications` without accessing macOS settings.
- On clean install and upgrade, verify the production and Beta containers
  remain independent. Check sign-in, logout, network recovery, browser
  links, the system share sheet, clipboard and Finder drag and drop.
  Use an authorized sandbox account for purchase, restore and lapse checks.
- Review the privacy disclosures, support links, release notes, signing
  and [desktop screenshot set](.github/ci-tools/AppStoreConnectTool/README.md)
  against the exact build. The offline screenshot review writes no store data.

## Mac Catalyst unit tests in CI

The `catalyst-build` job runs the hostless unit bundle with local ad hoc
signing. This also compiles the app, widget and UI tests. No developer
identity, Apple service entitlement or GUI session is needed. Use these
overrides only for the unit run and keep its build products separate from
signed local UI tests.

```sh
mkdir -p TestResults
xcodebuild test \
  -scheme Surround \
  -project Surround.xcodeproj \
  -configuration Debug \
  -destination 'platform=macOS,variant=Mac Catalyst,name=My Mac' \
  -derivedDataPath .build/catalyst-unit-tests \
  -parallel-testing-enabled NO \
  -enableCodeCoverage NO \
  -resultBundlePath "TestResults/Catalyst-$(date +%Y%m%d-%H%M%S).xcresult" \
  -only-testing:SurroundTests \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
  CODE_SIGN_ENTITLEMENTS= SWIFT_EMIT_LOC_STRINGS=YES
```

CI retains the result bundle for 14 days, including failures. After a
successful build it also saves `CatalystLocalizations.json` with the test
results. This report is informational. It checks strings extracted from
the Catalyst app, catalog coverage in every project language, format
arguments and plurals. The first parent supplies existing plural and
formatting exceptions. For a pull request's test merge this is its base.

To reproduce the report after the build above, choose a comparison
revision such as the base of your branch and use the same derived data.

```sh
git show origin/main:Surround/Localizable.xcstrings > TestResults/Previous.xcstrings
intermediates=.build/catalyst-unit-tests/Build/Intermediates.noindex
python3 .github/ci-tools/validate-localizations.py --all-locales \
  --structure-baseline TestResults/Previous.xcstrings \
  --stringsdata-root "$intermediates/Surround.build/Debug-maccatalyst/Surround.build/Objects-normal" \
  --output TestResults/CatalystLocalizations.json
```

The report lists Swift files and line numbers for missing or stale
keys. Use the real screen's translated title in previews. Mark English
diagnostics used only by a Debug fixture with `Text(verbatim:)` so
they stay out of the catalog. Every key the app target still extracts
must have an active entry.

### Inspecting a built Mac product

Use the bundle checker against the app inside a build or export. Pass
`production` or `beta` for the server, then `build`, `development` or
`distribution` for the expected signing environment.

```sh
xcrun swift .github/ci-tools/validate-catalyst-bundle.swift production development \
  "$derivedData/Build/Products/Debug-maccatalyst/Surround.app" \
  Surround/Localizable.xcstrings
```

CI uses `build` to inspect the app and its sole WidgetKit extension, the
channel identifiers, URL scheme, versions, minimum OS, multiple-window
support and privacy resources. Pass the matching source catalog as the
optional last argument to check both products’ language folders, translated
string values and plural entries. CI includes this packaging check even
when the separate source coverage report is informational. For a build
from another revision, use that revision’s catalog.

Signed checks also validate both code
signatures, common team, app group, sandbox and outgoing network access,
and the app's push environment. Use `distribution` on the exported app
to catch development push signing or an enabled debugger entitlement.
Verify delivery and purchases separately on the signed installation.

The app, widget and both iOS notification extensions compile the shared
service. Each target copies [PrivacyInfo.xcprivacy](Surround/PrivacyInfo.xcprivacy)
with the [API reasons](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)
for local and app group preferences, elapsed-time calculations and
pruning the app's own finished-game cache by modification date. Review
the archive's privacy report, data collection and store disclosures
separately whenever the account, notification or storage flows change.

## Unsigned Mac Catalyst builds

The main app and widget support the Mac-optimized Catalyst interface. The notification content and notification service extensions remain iOS-only, so the Catalyst app intentionally excludes them.

To check compilation alone, build the production app without signing.

```sh
xcodebuild build \
  -scheme Surround \
  -project Surround.xcodeproj \
  -configuration Debug \
  -destination 'generic/platform=macOS,variant=Mac Catalyst' \
  CODE_SIGNING_ALLOWED=NO
```

Build the Beta configuration independently:

```sh
xcodebuild build \
  -scheme 'Surround Beta' \
  -project Surround.xcodeproj \
  -configuration 'Beta Debug' \
  -destination 'generic/platform=macOS,variant=Mac Catalyst' \
  CODE_SIGNING_ALLOWED=NO
```

## OGS service and WebSocket test seams

The production client keeps its historical shared dependencies, while tests construct `OGSService` with explicitly scoped collaborators. Their complete API contracts live beside the declarations in [`OGSService.swift`](Surround/Services/OGSService.swift) and [`OGSWebsocket.swift`](Surround/Services/OGSWebsocket.swift).

| Type | Responsibility in tests |
| --- | --- |
| `OGSEnvironment` | Keeps the REST and WebSocket destinations explicit. |
| `OGSHTTPClient` | Lets service tests replace or isolate Alamofire and its cookie jar. |
| `AlamofireOGSHTTPClient.isolated()` | Creates an ephemeral session for one live test player. |
| `OGSWebsocketProtocol` | Lets service tests inject server events and inspect emitted commands without networking. |
| `OGSWebsocketTransport` | Replaces only WebSocket I/O while testing the real protocol engine. |
| `OGSWebsocketScheduling` | Replaces wall-clock time for reconnect, watchdog, ping, and callback-timeout tests. |
| `OGSWebsocketFrameCodec` | Tests framing and credential-redacted diagnostics independently of transport. |
| `OGSAnonymousConfigLoader` | Prevents anonymous-config REST requests in offline socket tests. |

Choose the narrowest seam for the behavior under test. `OGSService` event tests normally use an `OGSWebsocketProtocol` fake. `OGSWebsocket` tests use the real protocol engine with fake transport and scheduler implementations.

Every simulated account must own all of the following for its full lifetime:

- a distinct `AlamofireOGSHTTPClient.isolated()` instance;
- a distinct `UserDefaults` suite, removed during teardown;
- an `OGSRemoteSetting` scoped to those preferences (the service initializer creates this automatically when none is supplied); and
- a distinct `OGSWebsocket` configured for the same `OGSEnvironment`.

Keep `usesSurroundOverviewService`, `enablesAppSideEffects`, and `startsTimers` disabled unless the test explicitly covers those production behaviors. A real `OGSWebsocket.close()` is terminal: teardown should close it, and a later session should create a new instance rather than attempting to restart it. Deterministic tests normally also set `connectsAutomatically` to false. Setting `installsObservers` to false additionally skips the initial login check and debounced model observers that can initiate follow-up requests.

## Live OGS beta tests

To explore the beta site interactively, select the shared **Surround Beta** scheme in Xcode and run the app normally. Its dedicated build configurations select `https://beta.online-go.com` for both REST and WebSocket traffic, use a separate bundle ID and app-group suite, and bypass the production-only Surround companion service. The scheme does not contain account names or credentials.

The beta workflow is intentionally absent from push, pull request, and scheduled triggers. Its concurrency group allows only one play-through to use the shared account pool at a time.

The workflow fixes the destination to `https://beta.online-go.com` and provides these dedicated account names:

- `hakhoa`
- `hakhoa2`
- `hakhoa3`
- `hakhoa4`

Configure their shared password as the GitHub Actions secret `OGS_BETA_PASSWORD`. The workflow exposes it only to environment validation and the live test process. Do not put the password, cookies, CSRF values, or authentication frames in source, workflow inputs, logs, or test attachments. On failure, the workflow exports only XCTest attachments explicitly created by the suite after sanitizing them; it never uploads the raw result bundle, which may contain launch-environment metadata.

For a local run, export `OGS_BETA_PASSWORD` without placing it in a checked-in file. Then provide the same non-secret environment values used by the workflow:

```sh
export OGS_BETA_HOST=https://beta.online-go.com
export OGS_BETA_USERNAMES=hakhoa,hakhoa2,hakhoa3,hakhoa4
.github/ci-tools/validate-ogs-beta-environment.sh
```

When invoking `xcodebuild`, prefix those values with `TEST_RUNNER_` so Xcode passes them to the XCTest process and strips the prefix. For example, pass the password as `TEST_RUNNER_OGS_BETA_PASSWORD="$OGS_BETA_PASSWORD"`; do not add it to the shared scheme.

Every automated challenge and game must use the `surround-e2e-` name prefix. The live suite establishes that cleanup scope before creating anything, cleans current-run artifacts even when the scenario throws, and recovers stale prefixed artifacts before starting. It polls until cleanup is visible on all four accounts, falls back from cancellation to resignation when necessary, and closes every socket session during teardown. Cleanup must never cancel or resign an untagged challenge or game.
