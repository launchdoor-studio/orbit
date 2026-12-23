<p align="center">
  <img src="./assets/orbit-logo.png" alt="orbit" width="128" />
</p>

<h1 align="center">orbit</h1>

<p align="center">
  A Mac terminal with roomy tabs on top or down either side, and shells that outlive the window.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/built%20with-Swift-F05138?logo=swift&logoColor=white" alt="Built with Swift" />
  <img src="https://img.shields.io/badge/terminal-libghostty-c8875a" alt="libghostty" />
  <img src="https://img.shields.io/badge/platform-macOS%2014%2B-lightgrey" alt="macOS 14 or later" />
  <img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license" />
</p>

<p align="center">
  <img src="./assets/orbit-screenshot.png" alt="orbit with three tabs on top and one tab split into three panes" width="100%" />
</p>

---

orbit is a plain terminal for macOS. It keeps the familiar iTerm2 way of
working, with windows, tabs and split panes, and gives the tabs room to
breathe: rounded chips with an icon and a title, across the top or in a sidebar
on the left or right.

Terminal emulation and drawing come from [libghostty](https://ghostty.org), the
engine behind Ghostty. orbit adds the native Mac app around it: windows, tabs,
splits, settings, and a small background service that keeps your shells running.

## Features

**Tabs**

- **Three places for them.** On top, or in a sidebar on the left or the right.
  Pick one under View, or in Settings → General.
- Top tabs are chips with an icon and a title. Sidebar tabs are full rows with a
  selected pill. Drag either kind to reorder.
- Drag the sidebar's edge to resize it, and hide it with `⌃⌘S` when you want the
  whole width.

**Folders**

- A folder is a group of tabs with a space of its own: one per project, say.
  The tab bar shows the current folder's tabs, and the folder button at its
  start (`⌘⇧O`) lists every folder, with a search field and a New Folder
  button. Type a name that no folder has and Return makes that folder.
- In the sidebar, each folder's tabs sit under its name. Drop a tab on a folder's
  name, or use **Move to Folder** in a tab's menu, to move it.
- `⌘⇧N` makes a folder with a new tab in it, and `⌃⌘]` / `⌃⌘[` step through
  folders. Double-click a folder's name in the sidebar to rename it.
- A folder closes with its last tab, and `⌘Z` brings it back. Close Folder
  closes all its tabs at once.

**Panes**

- Split side by side (`⌘D`) or top and bottom (`⌘⇧D`), to any depth.
- Move between panes with `⌘⌥` and the arrows, or `⌘]` and `⌘[`. Every pane
  is drawn at full strength; if you'd rather the ones you're not in step back,
  turn on **Dim panes that don't have focus** in Settings.
- Drag a divider to resize, or double-click it to even the split. `⌃⌘` with the
  arrows moves a divider from the keyboard, and `⌃⌘=` makes every pane equal.
- `⌘⇧↩` maximizes a pane, and pressing it again brings the others back.

**Shells that stay**

- Every shell runs in a small background service, not in the window. Quit orbit,
  or let it crash, and the shells keep going. When you open orbit again, your
  windows, folders, tabs and splits come back, with each shell where you left it
  and its recent output replayed.
- Closing a pane, tab or window ends its shells. If a program is still running
  in one, orbit asks first and names it ("sleep is still running"). You can turn
  that off in the dialog or in Settings.
- **Changed your mind?** `⌘Z` reopens a pane, tab or window you just closed,
  with its shell and scrollback, for 5 seconds after you close it.
- **orbit → Quit and End All Sessions…** ends every shell and quits, keeping the
  layout for next time.

**Typing and pasting**

- `shift-enter` types a newline instead of sending the line, which coding CLIs
  such as Claude Code expect.
- `ctrl-v` with an image on the clipboard saves it to a file and types the
  path. With no image, `ctrl-v` reaches the program as usual.
- Dropping a file on a pane types its path. `⌘`-click opens links and file
  paths.
- Selecting text copies it. This can be turned off.
- Programs that show pictures, such as Codex, draw them in orbit: it answers to
  `TERM_PROGRAM=ghostty`, since its terminal is libghostty, which speaks the
  Kitty image protocol. `ORBIT_SESSION` still tells a script it runs in orbit.
- `⌘F` finds text in the scrollback. Every match is highlighted and the bar
  counts them ("3 of 12").

**Looks**

- 12 themes, six families in light and dark: Orbit, Gruvbox, One, Cursor,
  OpenCode and VS Code. Themes switch live.
- Window opacity and background blur, with a blur strength from a light haze to
  frosted glass, and an optional custom background colour.
- Any monospaced font, with line height and ligatures. JetBrains Mono is built
  in. Text is drawn a little heavier than Ghostty's default, nearer iTerm2;
  **Thicker text** turns that off.
- New panes open from their divider and closed ones fold away. Turning on
  Reduce Motion in macOS settings turns these animations off.

## Install

orbit needs macOS 14 or later.

To build it yourself, first build libghostty once, then bundle the app:

```bash
git clone https://github.com/launchdoor-studio/orbit
cd orbit
scripts/build-libghostty.sh     # once: builds GhosttyKit.xcframework (needs Zig 0.15.2)
scripts/bundle-orbit.sh --open  # builds swift/.build/Orbit.app and opens it
```

Copy `Orbit.app` to `/Applications` to keep it.

Everyday builds are signed ad hoc, which is enough to run them on the Mac that
built them. To give orbit to someone else, build it signed with a Developer ID
and notarized:

```bash
scripts/bundle-orbit.sh --notarize
```

This signs the app with the keychain's Developer ID Application certificate and
the hardened runtime. It then notarizes the app through
[`asc`](https://github.com/rorkai/asc) using your App Store Connect key, staples
the result, and writes `swift/.build/dist/Orbit-<version>.zip`, which opens on
any Mac without a warning.

## Keys

| Keys | Action |
| --- | --- |
| `⌘N` / `⌘T` | New window / new tab |
| `⌘⇧I` | Rename the tab (or double-click it); an empty name goes back to the shell's title |
| `⌘⇧O` / `⌘⇧N` | List the window's folders / new folder |
| `⌃⌘]` / `⌃⌘[` | Next / previous folder |
| `⌘W` | Close the pane, which closes the tab with its last pane |
| `⌘⇧W` | Close the window |
| `⌘Z` | Reopen what you just closed |
| `⌘D` / `⌘⇧D` | Split side by side / top and bottom |
| `⌘⌥←→↑↓` | Select the pane in that direction |
| `⌘]` / `⌘[` | Next / previous pane |
| `⌘⇧↩` | Maximize the pane, or bring the others back |
| `⌃⌘←→↑↓` | Move the divider |
| `⌃⌘=` | Make panes equal |
| `⌘⇧]` / `⌘⇧[` | Next / previous tab, also `⌃Tab` / `⌃⇧Tab` |
| `⌘1`…`⌘8`, `⌘9` | Select a tab, or the last tab |
| `⌃⌘S` | Hide or show the tab list |
| `⌘C` / `⌘V` | Copy / paste |
| `⌘F` | Find in the scrollback: `↩` / `⇧↩` for next / previous, `esc` to close |
| `⌘G` / `⌘⇧G` | Next / previous match |
| `⌘E` | Find the selected text |
| `⌘K` | Clear the screen and scrollback |
| `⌘+` / `⌘-` / `⌘0` | Bigger / smaller / actual size text, in the focused pane |
| `⌃V` | Paste a clipboard image as a file path |
| `⇧↩` | Newline instead of send |
| `⌘`-click | Open the link or path under the pointer |
| `⌘⇧P` | Command palette: every command and setting, found by typing |
| `⌘,` | Settings |

Every other key goes straight to the program, including `ctrl-c`, `ctrl-d` and
`ctrl-z`.

## Settings

`⌘⇧P` opens the command palette, which lists every setting with its value:
pick one to flip it or to choose from its values, which preview as you move
through them (Escape puts it back). `⌘,` opens Settings, with three panes:
General, Appearance and Text. Changes
apply as you make them and are saved to `~/.config/orbit/settings.json` (or
under `XDG_CONFIG_HOME`), a plain JSON file you can also edit by hand.

| Key | Default | Notes |
| --- | --- | --- |
| `theme` | `"Orbit Dark"` | Any theme name, e.g. `"Gruvbox Light"` |
| `fontFamily` | none | Any monospaced font. Leave it out for JetBrains Mono |
| `fontSize` | `13` | 6–72 |
| `lineHeight` | `1.4` | 0.8–2.0, as a multiple of the font size |
| `ligatures` | `true` | |
| `thickerText` | `true` | Heavier strokes, nearer iTerm2 |
| `cursorShape` | `"block"` | `"block"`, `"bar"` or `"underline"` |
| `background` | none | `"#rrggbb"` to replace the theme's background |
| `opacity` | `1.0` | 0.3–1.0 |
| `blur` | `false` | Blur what is behind the window when it is see-through |
| `blurStrength` | `50` | 5–100: low keeps shapes behind recognisable, high frosts them |
| `tabPlacement` | `"top"` | `"top"`, `"left"` or `"right"` |
| `sidebarWidth` | `230` | 160–420 |
| `sidebarCollapsed` | `false` | |
| `copyOnSelect` | `true` | |
| `dimInactivePanes` | `false` | Veil the panes of a split that don't have focus |
| `pasteImages` | `true` | `ctrl-v` pastes a clipboard image as a path |
| `shiftEnterNewline` | `true` | |
| `confirmClosingRunning` | `true` | Ask before closing a running program |
| `confirmEndingAll` | `true` | Ask before Quit and End All Sessions |

The window layout is saved next to the settings in `workspace.json`. On first
launch, orbit carries over the settings of botttle, its predecessor.

## How it's built

```
swift/
├── Sources/Orbit/          the executable: the app, `Orbit service` and `Orbit attach`
├── Sources/OrbitCore/      no AppKit: settings, themes, the pane tree, the saved
│   │                       layout, and the session service
│   └── Sessions/           the service that owns the shells, its socket
│                           protocol, and the replay buffer
├── Sources/OrbitMac/       the Mac app
│   ├── Terminal/           a libghostty surface in an NSView
│   ├── Tabs/               windows, the tab bar and sidebar, and split panes
│   ├── Preferences.swift   the Settings window
│   └── CloseGuard.swift    the "still running" confirmations
└── Tests/OrbitCoreTests/
```

Each pane runs `Orbit attach`, a small relay that connects to `Orbit service`
over a Unix socket. The service owns the shells and remembers each one's recent
output. When the app comes back, the relay reattaches and the output is
replayed. The service exits on its own once its last shell has ended.

## Development

```bash
cd swift
swift build          # debug build
swift test           # unit tests
cd .. && scripts/bundle-orbit.sh --debug --open
```

## botttle

orbit replaces botttle, the Rust and GPUI terminal that came before it.
botttle's code is still in `crates/botttle`, and its README is
[there](./crates/botttle/README.md) too.

## Acknowledgements

orbit is built on [libghostty](https://github.com/ghostty-org/ghostty) from the
Ghostty project. Its tabs take after [Rex](https://superlogical.com/rex).

## License

MIT. See [LICENSE](./LICENSE).
