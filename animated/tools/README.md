# Test tools for the animated build

Small programs for checking how windows move and where they end up. They drive the installed Window Tiler through its
own command line and through synthetic mouse events, and read window positions straight from the window server, so
what they report is what is on screen.

Only windows a tool opened are closed afterwards. A real app is only launched if it isn't already running, and only
quit if the tool launched it.

## Build

    cd animated/tools && mkdir -p bin
    for t in testapp wins trackall drag click dockicon follow unmin badges closebutton dockpin; do swiftc -O $t.swift -o bin/$t; done

`bin/` and `runs/` are not in git.

## What each one does

| Tool | Use |
| --- | --- |
| `testapp <cmdfile> <logfile>` | A scriptable app. Lines appended to the command file open, close, minimise, full-screen and tab its windows. Options on `open` make awkward windows: a minimum or maximum size, a size that snaps to a grid (like Terminal), slow redraws, frames applied late, native tabs. |
| `wins [floating]` | Every window (or every one at the floating level): id, pid, on screen or not, x y w h, owner. Also the screens. |
| `trackall <ms> <interval ms>` | Samples every window's frame for a while. One line per change: time, id, owner, x y w h. With `TRACKALL_START` set, the first line gives its start in the debug log's clock. |
| `drag x1 y1 x2 y2 [ms] [hold ms]` | A mouse drag. |
| `click x y [count] [cmd]` / `click key <keycode> [cmd]` | A click (a double-click with count 2, a command-click with cmd) or a key press (with ⌘). |
| `dockicon <app name>` | Where that app's Dock icon is (one line per icon for an app open twice). |
| `badges` | Window Tiler's Dock badges: where each is and how wide (a badge for two screens is wider). |
| `dockpin <app name>` | Pins that app's Dock icon (Keep in Dock). |
| `closebutton <window id> [tab <n>]` | Where that window's red button is, or the × of tab n in Brave or Chrome (tab 0: how many tabs). |
| `unmin <window id>...` | Un-minimises those windows, whoever's they are: for tests that minimise windows they didn't open. |
| `analyze.py <trace> <window id>` | Steps, gaps between steps and direction changes for one window in a `trackall` trace. |
| `matrix.py --seed N --steps N` | A random walk of opens, closes, moves, swaps, drags, minimises, tabs and full screens on test windows of every kind. After each action it checks every screen is in one of the 1 to 4 window shapes and that nothing jumped, wobbled or was slow to settle. Results in `runs/<stamp>-seedN/log.txt`. `--only a,b` limits the actions. |
| `appprobe.py [apps]` | Launches real apps one at a time beside test windows and records how each took to a half and a quarter tile. |
| `growleft.sh <window id>` | How a window's right edge behaves while it grows to the left (the hardest slide to keep steady). |
| `cross.sh [from] [to] [n]` | Traces a window moving to a tile on another screen. |
| `slots.sh [monitor]` | Minimise and restore, and macOS full screen and back: windows should return to the slot they left. |
| `restoreorder.sh` | Four windows, three of them minimised and brought back one at a time in several orders: all four should end up where they were every time. Minimises the windows that are open, and puts them back. |
| `least.sh [monitor] [minw] [minh]` | A window that can't shrink to its tile: it should get the room it needs and its neighbour the rest. |
| `leastdrag.sh [monitor]` | Beside such a window: the divider should follow a drag and stay where it's left, and dragging the neighbour across it should swap them once. |
| `leaststale.sh [minw] [minh] [real]` | A window that needed more than its share, and then doesn't: the two should go back to the same size. With `real` it still does, and should keep its room without being seen to change size. |
| `widepair.sh` | Windows of one app too wide to be side by side on the laptop: two should be stacked, or share a column beside a plain one; one minimised and restored should have its room at once. Minimises the windows that are open, and puts them back. |
| `thirdwide.sh [shots folder]` | Such windows of several apps: each one that arrives, new or restored, beside another or plain ones, should fill the screen, the others be minimised, and a red outline show for about two seconds. Not while the Mac is locked. Minimises the windows that are open, and puts them back, except a Unity editor's (Unity doesn't list a minimised window): click its Dock icon. |
| `giveway.sh` | A window that won't go narrower than 875 is open and another one opens: the wide one should get a red outline and be minimised, and the other have its room. Restored beside plain ones, it should fill the screen and they be minimised. Minimises the windows that are open, and puts them back. |
| `tallone.sh` | A window that won't go lower than 600, as WhatsApp's: narrow enough for half the screen, it should get a column to itself, straight away the second time its app is opened, and give way to a third other window; restored beside three, it should fill the screen with a red outline. Minimises the windows that are open, and puts them back. |
| `hubsafe.sh` | Not run by itself: keeps the scripts with stand-in Unity editors from running where they would quit the real Unity Hub. |
| `oneeditor.sh` | Stand-in Unity editors on the laptop: only one should show at a time, the one just opened or restored filling the screen with a red outline, without lying over the other first. One opened beside a plain window should fill it too. Minimises the windows that are open, and puts them back, except a real editor's. |
| `widestart.sh` | A stand-in Unity editor and a plain window both on the laptop as Window Tiler starts: the one in use should have the screen. Restarts Window Tiler twice. Minimises the windows that are open, and puts them back, except a real editor's. |
| `fifth.sh` | A fifth window on the laptop, with no other screen connected: a plain one floats and should be tiled as soon as there's a slot, a stand-in Unity editor should fill the screen, leaving only a dialog (which can't be minimised) floating. Then an editor that's slow to minimise: the one that sent it away should keep the screen. Minimises the windows that are open, and puts them back. |
| `tabs.sh [monitor] [other\|same] [n] [extra]` | New tabs in a tab group that shares a column (with `extra` more windows on the screen): the group should keep its slot and the column its halves. |
| `dragslow.sh [n] [other\|same] [x] [y]` | A slow-redraw window dragged from the laptop to the left screen: it should end in a tile there, not where it was let go. |
| `rowdown.sh [n]` | Claude's window (Electron) sent from the right half of the left screen to its bottom row: it should never drop onto the laptop screen below. |
| `bubble.sh [monitor] [count] [ms]` | Flashes a link-preview bubble (a help-tag window, as browsers show for links) at a window's bottom left: the window should keep its size and the bubble never get a tile. |
| `fillscreen.sh [monitor]` | Double-clicks a window's content, then its title bar: only the title bar should minimise the screen's other windows and leave it filling the screen. Restores them at the end. |
| `dockcmd.sh [monitor]` | Command-clicks a test app's Dock icon while another app's windows share its screen: it should come forward filling the screen with no Finder window opening, and again from minimised. Puts back every window it minimised, yours included. |
| `dockbadges.sh [first] [second]` | Two copies of one test app with windows on different screens: each copy's Dock icon should get its own one-screen badge. |
| `disabled.sh [monitor]` | Disables Window Tiler, then drags, resizes, opens, closes and minimises windows: each should stay as macOS leaves it. Enables it again at the end. |
| `closetab.sh [monitor] [same\|other] [tabs] [rounds]` | Closes the front tab of a group one at a time: the tab that comes forward should be the group's size from its first frame. |
| `tabmin.sh [monitor] [tabs]` | Minimises and restores a tab group beside a plain window: the group should come back to its slot on the same screen, its background tabs never get tiles, and nothing else move. |
| `sameframe.sh [monitor]` | A second window opened exactly on top of the first, as a JetBrains IDE opens a second project: each should get a tile of its own, with no hand-overs between them. |
| `closequit.sh [monitor]` | The red button: closing one of two windows leaves the app open, the last one (or one that only hides, as Slack's does) quits it, and one beside a minimised window doesn't. ⌘W does the same. |
| `closeany.sh [shot.png]` | A last window closed another way than those (as from a menu), just after a key press, should quit its app, and a pin shouldn't keep it in the Dock; one that goes by itself shouldn't. An app that refuses to quit should have its Dock icon flash red and be forced to after 20 s, and one whose icon stays after it has quit should flash too. Keep off the keyboard and mouse. |
| `bravetab.sh [app]` | A throwaway Brave with a temporary profile: the × of its last window's only tab, or ⌘W there, should quit it. The × of one of two tabs, or in one of two windows, shouldn't, nor while one of its web apps (a stand-in) is open (its Dock icon should flash red); that web app quitting then should quit it. |
| `videowindow.sh [app]` | A throwaway Brave with a temporary profile: a tab moved to a bare window, as the Windowed extension does with a video, should fill the Dock's screen with no gaps while it's alone there, and have them beside another window. A window a page opened (with an address bar) should keep its gaps. Minimises the windows that are open there, and puts them back. |
| `hubclose.sh [monitor] [plain\|behind\|back\|hub]` | A test app whose red button hides the whole app, as Unity Hub's does: it should stay hidden (and be asked to quit). `back` shows it again 50 ms later, `hub` runs it as a Unity Hub (needs a Unity editor open), which should be hidden again. |
| `hubaftereditor.sh [shown]` | A stand-in Unity Hub, hidden, and a stand-in editor that quits by itself (not its red button): the Hub should be quit after it. With `shown`, the Hub has a window showing and should be left running. |
| `dockscreen.sh [from]` | Opens test windows with focus on another screen: each should open on the Dock's screen, a second one of the same app too, one minimised on another screen when it's restored, and ones too wide for a share of it. |
| `minbadge.sh` | A test app's window shown, minimised and restored: its Dock icon should have a screen number badge, then none, then one again. |
| `unminhome.sh [rounds]` | A window on another screen minimised and restored, with a second window opening as it comes back, several times: it should come back on the Dock's screen every time, without being seen on the other screen first. |
| `unminrestart.sh` | A window on another screen minimised, Window Tiler restarted, then the window restored: it should come back on the Dock's screen. |
| `newwindow.sh [n]` | Opens test windows one at a time and prints where each was drawn as it opened: it should be in sight where its app put it for a frame or two at most, then grow into its tile. |
| `dropwide.sh` | A window too wide for its share, moved off the Dock's screen, then dragged back onto it and dropped: it should stay where it was dropped. |
| `report.sh [--titles] [lines]` | Everything a bug report needs (versions, screens, windows, config, the end of the debug log) as Markdown, for the bug report form: `report.sh \| pbcopy`. |
| `dragacross.sh [monitor] [ms] [extra]` | Drags a window slowly across its screen and prints any point where it falls behind the pointer (`follow` samples both). |

## Reading a `matrix.py` log

- `LAYOUT`: a window wasn't on a tile when everything had settled. This is the one that matters.
- `JUMP`: a window that should have slid covered most of the distance in one step.
- `WOBBLE`: an edge went back and forth during a slide. A window growing to the left always shows some: a position
  shows at once and a size about a frame later, so its right edge is briefly short on each step.
- `SLOW`: took more than 1.1 s to come to rest.

The `late`, `slow` and `slower` kinds are deliberately badly behaved apps. Jumps and wobbles from them are expected;
layout failures are not.

Also expected: a `JUMP` for a test window (or any AppKit window) going from the laptop up to a screen above it. macOS
keeps its title bar below the menu bar until it's put clear of that screen, so the way up is one step. Steps that go
into macOS full screen aren't judged for motion at all: the system slides every screen to the full-screen Space.

## Seeing why Window Tiler did something

    touch ~/.window-tiler.log

and restart Window Tiler. It then appends a line to that file for each decision that can't be seen from outside: a shape
rebuilt (`arrange`), a window corrected after a slide (`look`, `retry`), a minimum size learned (`least-size`), a
divider moved with the mouse (`divider`), a tab's tile handed on (`statuses`, `take tile`, `tab hand-over`). Delete the
file and restart to turn it off. The window numbers are the ones `wins` prints.


Known, and reported by the walk now and then as `unknown to Window Tiler` after `switch to tab`: a tab brought forward by
its app while another window has focus isn't always noticed until the next event (Window Tiler hears nothing, or looks
before the app has swapped the windows over). The new tab is already in the group's tile, so nothing is out of place
on screen; Window Tiler's list of windows is behind until then. A tab switched by a click or a key isn't affected.
