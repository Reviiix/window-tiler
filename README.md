# Window Tiler

<img src="./docs/assets/icon.png" width="128" align="right" alt="Window Tiler icon">

A tiling window manager for macOS that keeps every screen in a tidy shape and slides windows into place instead of
jumping them there.

- **Shapes, not trees to manage.** Each screen holds up to four tiled windows in a fixed shape: one fills the screen, two
  sit side by side, three are one big on the left with two stacked on the right, four take a corner each. A new window
  opens on the screen with the Dock, as a window restored from the Dock does, unless that screen already has four. Then
  it goes to the screen with the fewest windows; when every screen is full it floats until a slot comes free. A window that
  can't go as narrow as its share (Unity on a laptop) never squeezes the others: whichever arrived last has the screen,
  with a red outline to say why, and the other is minimised. A minimised window is moved while it's
  out of sight, so it comes out of the Dock straight onto the screen it's going to.
- **Closed means quit.** However an app's last window is closed, the app quits and leaves the Dock, and nothing stays
  pinned there. If it can't quit (a browser whose web app is still open, an app asking about unsaved work), its Dock
  icon flashes red. Finder stays, and Unity Hub does while an editor is open.
- **Animated.** Windows slide and resize smoothly between tiles, grow in when they open, and leave a shrinking shape
  behind when they close. Slow apps (browsers, Electron apps) are followed frame by frame, not snapped.
- **Videos to the edge.** A video popped out into a window of its own by the Windowed extension (Brave, Chrome) has no
  gaps round it while it's the only window on its screen.
- **Tabs understood.** A tab group (Finder, Terminal, Fork) keeps its tile when a tab is opened, switched or closed.
- **Drag to rearrange.** Drag a window onto another to swap them, or onto another screen to move it there.
- **Gets out of the way.** Disable it from the menu bar (or `window-tiler enable off`) and windows are left to macOS.
- **Plain text config** in `~/.window-tiler.toml`, with key bindings for every command.

## Install

Window Tiler is built from source on the Mac it runs on. Swift from the Xcode Command Line Tools is enough.

```bash
git clone https://github.com/Reviiix/window-tiler.git
cd window-tiler
./animated/build-and-install.sh
```

This builds the app and its command line client, installs `Window Tiler.app` in `/Applications`, links
`window-tiler` into `/opt/homebrew/bin`, and starts it. On first start, turn Window Tiler on in
**System Settings > Privacy & Security > Accessibility**. From macOS 27.3 it goes in **System & App Protection Override**
there instead, allowed for all apps. A permission given before updating to 27.3 stays.

## Configure

Window Tiler reads `~/.window-tiler.toml` (or `$XDG_CONFIG_HOME/window-tiler/window-tiler.toml`). Without one it uses
[the default config](./docs/config-examples/default-config.toml). Every command is described in
[docs/commands.adoc](./docs/commands.adoc), and the config in [docs/guide.adoc](./docs/guide.adoc).

## Report a bug

Open an issue with the **Bug report** form. It asks for a screen recording and the output of
`animated/tools/report.sh | pbcopy`, which lists the screens, windows and config. To record what Window Tiler decided
and why, turn on the debug log first: `touch ~/.window-tiler.log`, restart Window Tiler, make the bug happen.

For something new, or a change to how something works, use the **Feature** form.

## Develop

- `./animated/build-and-install.sh` builds, installs and restarts the app.
- `./swift-test.sh` runs the unit tests.
- `animated/tools/` holds the tools for checking how windows move on a real Mac: test apps, frame trackers, a random
  walk through window actions, and a test for each fixed bug. See [its README](./animated/tools/README.md).

## Licence

MIT. See [LICENSE.txt](./LICENSE.txt), and [legal/](./legal/README.md) for the licences of bundled dependencies.
