# Surround on Mac

Open `Surround.xcodeproj`, choose **Surround** or **Surround Beta** and select
**My Mac (Mac Catalyst)**. The app and widget build for Mac. The notification
content and service extensions run only on iPhone and iPad.

To try the board without an OGS account, choose **Help ▸ Demo Game**. You can
play both colors locally. Press ⌘L or click the keyboard button below the
board to enter a coordinate.

- [Keyboard shortcuts](#playing-from-the-keyboard)
- [Board and panels](#arranging-the-board-on-mac)
- [Game windows and links](#working-with-several-games)
- [VoiceOver](#adjusting-a-game-with-voiceover-on-mac)
- [Open challenges](#joining-a-game), [Rengo](#organizing-a-rengo-game) and [saved setups](#saving-a-game-setup)

## Playing from the keyboard

Commands follow the front window. On Mac, press **⌘,** to open Settings
and **⇧⌘A** for Activity. Choose **Help ▸ Keyboard Shortcuts** to look up
a command while playing.

The shortcuts below also work on iPad with a hardware keyboard.

| Action | Shortcut |
| --- | --- |
| New game · New main window · Open game link | ⌘N · ⇧⌘N · ⌘O |
| Home · Public Games · Messages · Profile · Web Version | ⌘1 through ⌘5 |
| Back · Next or previous game that needs you | ⌘[ · ⌃Tab or ⇧⌃Tab |
| Analysis or Playback · Chat · Focus chat input | ⌥⌘A · ⌥⌘C · ⌥⌘L |
| Previous or next move · Previous or next branch | ← or → · ↑ or ↓ |
| First move · Back to live | ⌘← · ⌘→ |
| Zen mode · Board coordinates | ⌃⌘Z · ⌥⌘B |
| Enter a coordinate · Submit the pending stone · Clear it | ⌘L · ⌘Return · Escape |

### Playing a move

Hover over a legal point to preview a stone. Click the point or choose
**Game ▸ Enter Coordinate…** and enter a point such as D4. A1 is at the
bottom left and the letters skip I. If the board moves, resizes or changes
position during a drag, release and choose the point again.

During play, typing a coordinate always leaves a stone for you to review,
even if you enabled automatic submission for clicks and taps. Escape clears
it first, then exits Zen mode. Pass, resignation, cancellation and accepting
removed stones each require confirmation.

### Exploring variations

In **Analysis**, select the stone tool and use ⌘L or **More analysis actions ▸
Enter Coordinate…** to add a move to the selected variation. Return adds the
move locally. Use ← and → to step through it or ⌘→ to return to the live
position. Closing Analysis leaves the game unchanged. Playback is read-only.

On Mac, hover over a stone in the tree to see its move number, color,
coordinate and line. VoiceOver describes the same point or pass and
identifies conditional moves. Two lines can play at the same point on the
same turn. Use ↑ and ↓ to compare them.

Select a label, shape or eraser instead of the stone tool to mark an
intersection with ⌘L. Selecting the same kind of mark at that point removes
it. VoiceOver includes the labels and shapes when reading each row.

During free handicap placement, chat previews and Analysis keep Black on
move until the last handicap stone. White can plan a conditional reply
once Black has just one handicap stone left to place.

### Scoring

During scoring, either player can use ⌘L to select a group or a single
point. Press Return to review the affected intersections. Escape cancels.
**Send Change** (⌘Return) updates the marks. Accepting the score is a
separate step. If the proposal changes, reopen it to review the new marks.

## Arranging the board on Mac

Open Chat and Analysis together to compare a variation with the game.
Hover over a variation or move number for a preview. Click to pin it
and click again to return. If a stone is waiting for you to submit it,
hovering leaves it in view.

Drag a panel heading to either side of the board. Analysis and Playback
can also sit below the board. Right-click a heading for the same choices.
Choose **View ▸ Reset Game Layout** to restore the default arrangement.

## Working with several games

On the Mac, the avatar beside Analysis takes you to the same waiting game
as ⌃Tab. A wider window shows the time and opponent’s name. Open Activity
for the full list. With a stone on the board awaiting submission, clear
it with Escape or submit it before cycling through games. If you started
a challenge from Home, finish or close that form first. If another tab
or profile covers your analysis on Home, return to the board before
cycling. Chat keeps a draft for each game in that window.

### Opening and moving games

Dedicated game windows stay on their own board. From a player's profile
in a game window, choosing another game opens its own window. Choosing
the original game returns to the board you left. Use the Back button
to return from a picker to a challenge you are editing.

Right-click a board, a history entry, or a live game in Now or Activity
and choose **Open in New Window**. If that game already has a window,
Surround brings it forward.

To take your analysis with you and return the main window to its previous
screen, choose **Window ▸ Move Game to New Window**.
Finish any chat draft and submit or clear a pending stone first. A local
demo can move with its trial theme and its unsubmitted stone. If you
switch tabs, return to the demo to move it. A demo on Home pauses turn
shortcuts in that window until you close the demo or move it to its own
window. On Mac, **Settings ▸ Gameplay** can open a demo even after you
close the last main window.

If you have two views of a game, sending a move in either one pauses
play in both until the server answers and the board catches up. If the
connection drops, Surround checks the position before allowing a retry.

On Mac and iPad with multiple windows enabled, a notification or widget
link can use another window to leave a pending stone, a local variation,
board annotations, a demo or a challenge form in place. This also works
for games opened from a profile. A link to your pending move or study
can bring its tab back into view.

### Notifications, messages and links

The Mac main window shows turns in Now and Activity. With notifications
enabled, a turn can also appear as a silent banner while Settings or a
different game window is in front. Click the banner to go to the game.

Each window keeps a separate private message draft and reading position
for each conversation. Within a window you can pick up the same draft
from Messages or a profile. Signing out or switching accounts clears them.

Use **File ▸ Copy Game Link**, **Share…**, or drag a game row to share
its web address. Drop a game link into Surround or paste it in
**File ▸ Open Game Link…**. Only HTTPS game addresses for the selected server
are accepted. Production links and Beta links stay separate.

If the game can’t load, choose **Try again** or open the same link again.
While it’s loading, you can use **Back** to leave the page. A late reply
won’t move you back to that game.

### Restoring windows

The system can restore window destinations and panel choices on relaunch.
Keep any important analysis elsewhere before quitting. Unsent messages,
unplayed online moves and local analysis branches are not saved with
the window.

## Adjusting a game with VoiceOver on Mac

VoiceOver reads the board as one element. Adjust its value to hear the
stones on each row, including dead stones and neutral points. The board
also offers coordinate entry on your turn and during scoring.

In New Game, each stepper announces the setting and its current value.
Adjust Width or Height to choose a standard 9×9, 13×13 or 19×19 board.
For a rectangle, turn off Ranked and choose Custom under Board size.
You can then change the two dimensions independently.

### Choosing a clock

Advanced time settings keep a duration from a saved setup or rematch
until you change it. If the period is 37 seconds, one step down sets it
to 35 seconds and one step up sets it to 40.

You can compare clocks in the same draft without losing your edits.
Reverting to the standard time setting resets only the current speed.
In Fischer, the maximum covers both the starting time and the increment.

OGS estimates the speed from the clock and the board size. If the estimate
differs from the selected speed, you’ll see it beside the time settings.
You can keep the clock or adjust it before creating the game.

## Joining a game

You can leave **Quick Match** open or check **Activity** while a live
search runs. When a match starts, the board opens automatically. If
you’ve picked another game or started a new challenge draft, Surround
can open the match in a separate window. You can also find it on Home.

Open **New Game ▸ Open Challenges**. When only team games are available,
the list opens on Rengo. After you choose a category, it stays selected
as games come and go. On Mac, the switch stays above the scrolling list.

On Mac, click a player’s name to view their profile. Back returns to the
same list. If you’re organizing a Rengo game, the player menu also lets
you assign teams. A game you host stays on Home even if you aren’t on a
team yourself.

Hover over Accept or Join, or focus it with VoiceOver, to check the
player, board, rules and clock. While reconnecting, you can still open
a player’s profile. Wait for the connection to return before responding.

If a reply is lost, check your games and challenges before trying again.
Surround doesn’t repeat the request. Accepting a live invitation opens
the game. A correspondence invitation adds a game to Home. A game you
choose from Open Challenges opens directly at either speed. If you’ve
already picked another game, started a study or opened a new challenge
form, find the accepted game on Home when you're ready. If two games
are accepted in one window, the last one you chose stays in front even
when the replies arrive in reverse order.

## Organizing a Rengo game

Open the waiting game in **Activity**. On Mac, choose a player’s name to
see their profile or move them between teams. On iPhone and iPad, tap
their avatar. You can organize the game without playing in it.

Start becomes available once at least three players are assigned, with
someone on each team. Wait for the team change to finish before starting
or canceling the game from any window. If a reply is lost, check the
teams before making another change.

## Saving a game setup

In **Preferred Settings**, select the pencil to edit a setup. You can
change the rules, time control and board without creating a challenge.
The trash button asks you to confirm which setup to remove.

If OGS can’t confirm a save, your edits stay in the form. If a challenge
couldn’t be confirmed, check your challenges before trying again. It may
already have gone through.

---

See [Mac and iPad verification](TESTING.md#mac-and-ipad-window-checks)
for the offline journeys, system integration checks and release limits.
