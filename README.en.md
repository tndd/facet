<p align="center">
  <img src="./Resources/AppIcon.png" width="128" height="128" alt="Facet App Icon" />
</p>

<h1 align="center">Facet</h1>

<p align="center">
  A lightweight, native macOS menu bar utility combining a launcher, notes, a terminal, clipboard history, input remapping, window &amp; mouse controls, menu bar organization, system monitoring, and anti-sleep.
</p>

<p align="center">
  <a href="README.md">日本語</a> · <a href="README.en.md"><b>English</b></a> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.0%2B-black?logo=apple" alt="macOS 14.0+" />
  <img src="https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white" alt="Swift 5.9+" />
  <img src="https://img.shields.io/badge/Dependencies-Zero-brightgreen" alt="Zero Dependencies" />
  <img src="https://img.shields.io/badge/License-GPLv3-blue" alt="GPLv3 License" />
</p>

---

## Concept

On macOS, achieving a comfortable daily workflow often means keeping **5 to 8 separate background apps** running—a launcher, clipboard manager, IME switcher, scroll fixer, menu bar hider, system monitor, and keep-awake tool.  
Facet consolidates them into a **single native Swift / AppKit + SwiftUI app** with **zero external Swift package dependencies** and **no Screen Recording permission required**, reducing permission sprawl, hotkey conflicts, and idle power draw.

---

## Features

### 1. Quick Launcher & Clipboard History
- **Low-power app launcher** (`⌥ Space` / `⌘ Space` / `⌃ Space`):
  - `kqueue`-based app indexing for near-zero idle CPU usage
  - Alfred-style frecency & query-latch ranking
  - Optional System Settings pane indexing
  - Automatic switch to ASCII input on open (restores the previous input source on close)
  - Customizable window scale, width scale, and visible result count; `⌘ ,` opens Launcher settings directly
- Open **file search** with a leading space, `'`, or `f` followed by a space. App search combines the local index and Spotlight.
- Open **clipboard history** with `cb`, `clip`, `⌥ ⇧ V`, or `⌘ ⇧ V`. Selecting an entry copies it by default. You can enable automatic paste in Settings. Monitoring pauses when the display sleeps and skips entries marked as concealed.
- **Shortcut warnings** check enabled macOS shortcuts and the configured hotkey of a running Raycast instance.
- Start a **quick note** with `k`, `n`, or `m` followed by a space. You can customize these prefixes. Search for `note` or `keep` to open the board and organize notes with labels, colors, and floating stickies. Use `⌘ +` and `⌘ -` to zoom in 5% steps from 75% to 140%.
- Open the **quick terminal** with `t` followed by a space to run a local shell with Tab completion for commands and paths.

### 2. Key Remapping, Eisu/Kana Switching & Force Touch
- **Fn-free top-row function key remapping** (`hidutil` integration):
  - `F4`: Launch / focus a chosen `.app`
  - `F6`: Toggle Light / Dark appearance
  - `F7` / `F9`: Keyboard backlight down / up (with native macOS HUD)
  - Custom key mapping via the built-in key recorder
- **Left / Right Command single-tap Eisu / Kana switching**: Automatically cancels when combined with other keys or mouse clicks. Supports left/right swap and configurable tap duration threshold (ms)
- **3-Finger Force Touch**: Stage 2 trackpad deep-press triggers actions such as Screen Saver, Lock Screen, Toggle Appearance, or Toggle Anti-Sleep with haptic feedback

### 3. Window Manipulation & External Mouse Controls
- **Click-free modifier + hover window control**:
  - Hold `Ctrl` and move the cursor to drag windows
  - Hold `Option` and move the cursor to resize using a 9-zone grid
- **External mouse-only scroll control** (leaves trackpad scrolling untouched):
  - Three modes: **By Lines (default)**, **By Pixels**, and **Multiplier (OS standard)**, plus direction inversion
  - Horizontal mouse scroll switches macOS Spaces with configurable cooldown

### 4. Menu Bar Modes & Icon Drawer
- **Three display modes** (remembers `⌘ + drag` position):
  - **Hidden**: Zero menu bar footprint; reopen settings anytime via a launcher
  - **Single Icon**: Framed icon with three meter bars (turns green when Anti-Sleep is active)
  - **Expanded**: Compact CPU / GPU / RAM bars with a translucent green background when Anti-Sleep is active
- **Selective menu bar icon hiding**: Works without Screen Recording permission and supports notched Macs. Separates third-party and macOS system icons for individual hide/restore control

### 5. System Monitoring & Anti-Sleep
- **Compact click popover**: CPU / GPU / Memory bars, sound controls, remaining time & drain-slope summary, and a 24-hour battery chart
- **Detailed monitoring tabs**: Performance (memory pressure & per-app power rate) and Battery (history, drain rate & sleep diagnostics)
- **Battery diagnostics** show estimated energy shares among processes while the display was off. Open Details and fetch the log to compare charge changes and dark wake reasons for battery sleep periods of at least 30 minutes over the last seven days.
- **Anti-Sleep**: Prevents idle and clamshell sleep (while still allowing the display to sleep), backed by a watchdog helper that safely restores system settings on unexpected exit

### 6. Sound (macOS 14.2+)
- **Per-app volume (0–150%), mute and output device**, using Core Audio process taps (no virtual audio driver)
- **10-band equalizer**, system-wide or per app, with built-in and custom presets
- Dictation start and stop sounds are left unprocessed and played by macOS directly
- Requires the **System Audio Recording** permission, which macOS shows with a recording indicator. Audio is never stored or sent. Only audio that needs processing is tapped, and only while it is playing
- Browsers are adjusted as a whole app, not per tab

---

## What Facet Replaces / Consolidates

| Category | Examples of Standalone Apps |
| :--- | :--- |
| Launcher / Clipboard | Alfred / Raycast / Maccy |
| Key Remap / IME Toggle | ⌘英かな / Karabiner-Elements (basics) |
| Gestures / Windows | BetterTouchTool (basics) |
| Mouse Scrolling | LinearMouse / Mos |
| Menu Bar Organizer | Ice / Bartender |
| System Monitor | Stats / iStat Menus |
| Keep-Awake | Amphetamine / KeepingYouAwake |

---

## Requirements & Permissions

- **OS**: macOS 14.0+ (verified on Apple Silicon)
- **Toolchain**: Swift 5.9+ / Command Line Tools (zero external Swift package dependencies)
- **Permissions**: **Accessibility** only (Screen Recording is *not* required)

> Running `MenuDrawer`, `BetterTouchTool`, or `LinearMouse` alongside Facet may cause conflicts with menu bar hiding or input interception. Facet surfaces a quick prompt to quit conflicting apps from the dashboard.

---

## Build, Test & Install

Run the full suite locally before merging. GitHub Actions runs it on code and build changes to main. Manual runs let you select a group and a runner (arm64 by default, with Intel available if queues are long).

```sh
./scripts/verify.sh

# Select one or more suites, or omit names to run the whole group
./scripts/verify.sh core input launcher    # input / power / launcher / terminal
./scripts/verify.sh app terminal notes     # input / terminal / launcher / notes

# Release build (outputs build/Facet.app)
./scripts/build.sh

# Install to /Applications/Facet.app, remove leftover build bundle & launch
./scripts/install.sh
```

`build.sh` stamps `CFBundleVersion` with the git commit count and short hash, and signs the bundle using the local `MenuDrawer Local Signing` certificate when available (falling back to ad-hoc signing otherwise).

---

## Project Layout

```text
Sources/
├── Facet/          # AppKit / SwiftUI app (UI, Input, Launcher, Notes, Drawer, Power)
├── FacetCore/      # Config models, Eikana state machine, scroll/resize/launcher logic
├── MonitorCore/    # CPU / GPU / memory / battery sampling, Powerlog & sleep diagnostics
├── AntiSleepCore/  # Anti-sleep session & crash-recovery switch
├── CMetrics/       # Low-level IOKit / Mach metrics
├── CMultitouch/    # Trackpad multitouch / force-touch bridge
├── CTerminal/      # Pseudoterminal (PTY) bridge
└── FacetTests/     # Standalone unit test runner
```

---

## License

[GNU General Public License v3.0](LICENSE) (see [THIRD_PARTY.md](THIRD_PARTY.md) for third-party notices).

Facet is distributed under GPLv3 because its menu bar item movement code incorporates code from Ice.
