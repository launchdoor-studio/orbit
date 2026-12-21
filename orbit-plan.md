# Plan: orbit in Swift: iTerm2's look with Rex-style tabs

## What we're aiming for
- Look and behaviour like iTerm2: a native tab bar, split panes, the Preferences layout (Profiles, Appearance, Keys), a hotkey window and a status bar. orbit keeps its own name, icon and copper theme. (Renamed from botttle; the repo is now `launchdoor-studio/orbit`.)
- Tabs that look like Rex's (superlogical.com/rex). Rex's group headings in the tab list (e.g. "content") come later.
- Just a terminal: no agent features. No program-state tracking, status lights, sidebar, Activity view, agent hooks, restart commands, `orbit` CLI or MCP server. (Decided 2026-12-21, after milestone 3 had built them; they were removed.)
- Out of scope for this version: the browser pane (WKWebView, Helium cookies, per-site approvals). `browser.rs`, `browser_agent.rs` and `helium.rs` aren't ported, and the browser MCP tools are left out.

## Motion and safety
- Animations for every structural change:
  - A tab opening grows into place, and a closing tab shrinks out while its neighbours slide over.
  - A new pane splits open from the divider, and a closing pane collapses as its sibling fills the space.
  - Zooming in and out changes smoothly.
- All motion is spring-based, takes 150–250 ms, can be interrupted, and respects Reduce Motion. The curves live in one `Motion` module, which replaces `motion.rs`.
- Confirmation sheets for destructive actions:
  - Closing a tab, pane or window while something is running, naming what's running, e.g. "npm is still running".
  - Quitting with sessions that are still busy.
  - Killing a session or clearing scrollback.
  - Resetting settings or deleting a profile.
- Each sheet has "Don't ask again", with a setting per action. ⌘Z reopens a closed tab or pane for a few seconds, along with its scrollback.

## Architecture
- Terminal engine: libghostty, through its C API. Rex is built on it too, and it gives us a fast, correct VT core. SwiftTerm stays as the fallback if the libghostty API turns out to be too unstable.
- SwiftPM packages, with no AppKit in the core so Windows and Linux can reuse it:
  - `OrbitCore`: sessions, PTY and settings.
  - `OrbitMac`: AppKit windows, tabs and splits, plus libghostty's Metal surface.
- The session service runs out of process, like today's `terminal/service.rs`, so shells survive app restarts and updates. It's built so remote servers (SSH or Tailscale) can be added later.
  - As built: libghostty owns each surface's PTY, so a surface runs `Orbit attach` (set once as the terminal config's `command`; the session id comes from `ORBIT_SESSION`). The relay connects to `Orbit service`, which owns the real PTY and shell, keeps 2 MB of recent output per session, and replays it on reattach, then sends SIGWINCH so full-screen programs redraw. Shell integration for fish and zsh is injected by the service, since Ghostty only injects it into shells it starts itself.

## Improvements over the Rust app
- Native AppKit throughout: real window tabs, VoiceOver support for the terminal, and Shortcuts and Services.
- Splits from the keyboard (split, resize, zoom, close), a drag-to-rearrange pane tree, and saved arrangements.
- Shell integration marks (jump between prompts, rerun a command), triggers, and inline images.
- Session restore: scrollback comes back for every tab.
- Settings are stored as versioned JSON and migrated from the current Rust settings file.
- The rename from botttle to orbit happens in this port, not in the Rust app. On first launch orbit:
  - Imports `~/.config/botttle/settings.json` and `workspace.json` into `~/.config/orbit/`, and leaves the old files in place.
  - Uses the bundle ID `dev.orbit` (was `dev.botttle`) and the environment variables `ORBIT_SESSION`, `ORBIT_CONTROL_SOCKET` and `ORBIT_RUNTIME_DIR` (were `BOTTTLE_*`).

## Milestones
Status (2026-12-21): milestones 1, 2 and 3 are done (tabs on top, left or right, set from View), and from milestone 4 so are splits, the Settings window, animations, close confirmations and ⌘Z to reopen what you closed (profiles, the hotkey window and the status bar are left out unless wanted), except the latency comparison with the Rust build, which needs a measuring tool such as Typometer and Accessibility permission. Build with `scripts/build-libghostty.sh` once, then `scripts/bundle-orbit.sh`.

1. Spike (1 week): libghostty in an NSView, a shell running, input latency measured against the Rust build.
2. Core: PTY, the session service, keys, mouse, hyperlinks, image paste, themes.
3. Rex-style tabs: the tab bar's look.
4. The iTerm2 look: splits, Preferences, status bar, hotkey window, profiles, plus every animation and confirmation sheet.
5. Ship it: signing and notarization (done: `scripts/bundle-orbit.sh --notarize`), Sparkle updates (skipped for now, 2026-12-21), and migration of the Rust app's sessions and settings from botttle's paths. Update the README, `site/`, the botttle.dev homepage link and the launchdoor.studio product and nav entries to orbit.
6. Later: Windows and Linux front ends on top of `OrbitCore`, then remote servers.

## Risks and checks
- libghostty's embedding API is still young. Pin a version and wrap it behind our own small interface.
- Swift has no AppKit on Windows or Linux, so each platform needs its own UI. Only the core is shared.
- Checks: latency and throughput benchmarks, vttest and esctest conformance, and screenshots of the test window only.
