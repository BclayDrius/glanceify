<div align="center">

<img src="assets/icon-1024.png" alt="Glanceify app icon: liquid glass dashboard tiles" width="148" />

# Glanceify

### Turn your MacBook's built-in screen into a live dashboard, even with the lid open next to an external monitor.

Clock · AI agents · messages · mail · calendar · to-dos · system stats · now playing — in native **Liquid Glass** for macOS 26.

[![Platform: macOS 26+](https://img.shields.io/badge/macOS-26%2B-111?style=flat-square&logo=apple&logoColor=white)](#install)
[![Swift 6.2](https://img.shields.io/badge/Swift-6.2-F05138?style=flat-square&logo=swift&logoColor=white)](Package.swift)
[![License: MIT](https://img.shields.io/badge/license-MIT-2ea44f?style=flat-square)](LICENSE)
[![No dependencies](https://img.shields.io/badge/dependencies-0-7c6cff?style=flat-square)](Package.swift)
[![Idle CPU ~2%](https://img.shields.io/badge/idle%20CPU-~2%25-18c1e8?style=flat-square)](#performance)
[![Windows: in progress](https://img.shields.io/badge/Windows-in%20progress-555?style=flat-square&logo=windows&logoColor=white)](#roadmap)

**English** · [Español](README.es.md) · [Docs](docs/REFERENCE.es.md) · [Website](https://bclaydrius.github.io/glanceify/)

<img src="assets/gif/hook.gif" alt="¿Sabías que la pantalla de tu Mac puede hacer mucho más que solo mostrar contenido? — Glanceify intro" width="62%" />

<sub>Demo data shown. ▶ <a href="https://github.com/BclayDrius/glanceify/raw/main/assets/video/glanceify-intro.mp4?raw=1">Watch the full 1-minute tour (MP4)</a> · <a href="https://github.com/BclayDrius/glanceify/raw/main/assets/video/glanceify-social.mp4?raw=1">Vertical cut for social</a></sub>

<img src="assets/screens/hero.png" alt="Glanceify running full screen on a MacBook Pro's built-in display: clock, agents, messages, calendar and system stats as Liquid Glass cards" width="100%" />


</div>

---

## See it move

<table><tr>
<td width="50%"><img src="assets/gif/name-dashboard.gif" alt="Glanceify dashboard reveal" /></td>
<td width="50%"><img src="assets/gif/widgets.gif" alt="Clock, messages, calendar and to-dos widgets" /></td>
</tr><tr>
<td><img src="assets/gif/agents-audio.gif" alt="AI agents, per-app volume and system stats" /></td>
<td><img src="assets/gif/open-source.gif" alt="Open source, free, no conditions" /></td>
</tr></table>

Free, open source (MIT), no strings attached. Contributions are always welcome — issues, ideas and pull requests.

<details><summary>📱 Vertical cut for TikTok / Reels / Shorts</summary>

<img src="assets/gif/social-vertical.gif" alt="Glanceify vertical social cut" width="240" />



</details>

---

## The problem it solves

You work on an external monitor and leave the MacBook **open** beside it — for the speakers, to keep the Mac awake, for the webcam, because you want a document in view, or just because closing it kills your setup. Meanwhile that gorgeous 14″/16″ Retina display sits there **black and useless**.

Glanceify takes over that built-in screen and fills it with what you actually glance at all day, in one glass-clear layout:

| You want to… | Glanceify shows… |
|---|---|
| Put the idle built-in screen to work instead of leaving it black | A calm, animated, nearly idle dashboard (≈2 % CPU) |
| Watch your **AI coding agents** (Claude Code, Antigravity, Codex, Gemini, ChatGPT…) | Live state: working, waiting for you, done — with the task list |
| Keep an eye on messages without alt-tabbing | Unread iMessage / WhatsApp / Gmail with one-tap hide |
| Know what's next | Calendar + Reminders, plus quick-add with a global hotkey |
| Monitor your machine | CPU, GPU, RAM, disk, network, temperatures, fans, top energy app |
| Use the built-in screen as a clock / ambient display | Analog & digital faces, auto-themed from your wallpaper |
| Control audio from the corner of your eye | Now playing, synced lyrics, **per-app volume mixer** |
| Run a streaming / video-call desk | Mic & output switching, USB port control, night mode |

> Other reasons people leave the lid open: Touch ID within reach, a built-in webcam at the best angle, keeping Handoff/Continuity targets alive, a dock that prefers an open lid, or a desk that simply looks better with a live screen. Glanceify makes all of them *useful*.

## Features

- **Eight widgets, five layouts.** Clock, Agents, Messages, Mail, Calendar, To-dos, Resources and Temperatures on Bento, Arc, Center, Diagonals and Staircase templates — or write your own in JSON.
- **Real Liquid Glass.** Uses the system `NSGlassEffectView` / `glassEffect`, not a fake blur. Contrast is computed from your wallpaper so text always stays ≥ 4.5:1.
- **AI agent monitor.** Reads Claude Code sessions, Antigravity, Codex, Gemini, ChatGPT tabs and more; shows who is waiting for you.
- **AI copilot (optional).** Hourly review of to-dos, calendar, mail and messages with reply drafts. It never sends anything. Fallback chain: Antigravity CLI → Claude Code → local Qwen → Gemini API (opt-in).
- **Per-app volume mixer** with Core Audio process taps. Volumes are remembered per app.
- **Synced lyrics** (YouTube captions, YouTube Music, LRCLIB, NetEase) with on-device translation.
- **USB peripherals panel.** Per-port power on supported hubs, night mode, RGB keyboard lights, audio device formats.
- **Fan & thermal control** via an optional helper, with a smart curve.
- **Privacy first.** No analytics, no accounts, no server. `⌃⌥P` hides message/mail content instantly. Demo mode (`--demo`) shows invented data only.
- **Tiny.** One process, SwiftUI + AppKit + Core Animation, zero third-party dependencies.

## Install

Requires **macOS 26 (Tahoe) or later**, Apple silicon recommended, Xcode 26 / Swift 6.2.

```bash
git clone https://github.com/BclayDrius/glanceify.git
cd glanceify
scripts/build-app.sh install
```

That builds in release mode, signs the app locally, copies it to `/Applications/Glanceify.app` and opens it. Without `install` it only leaves the `.app` in `build/`.

Try it without granting any permission, with invented data:

```bash
/Applications/Glanceify.app/Contents/MacOS/Glanceify --demo
```

Glanceify has no Dock icon. Control it from its menu-bar icon: Settings, next template, pin template, hide content, pause, quit.

### Permissions (all optional, asked only when needed)

| Permission | Used for |
|---|---|
| Calendars / Reminders (full access) | Calendar and To-dos widgets |
| Full Disk Access | iMessage and WhatsApp widget |
| System audio recording | Per-app volume |
| Contacts | Names instead of numbers in iMessage |
| Admin (one-time) | Fan control helper `glanceify-smc` |

No Accessibility, Input Monitoring or Screen Recording permission is needed.

## Performance

Measured on an M1 Pro, on battery, all eight widgets with system Liquid Glass:

| Mode | App CPU | Whole-machine GPU |
|---|---|---|
| Ambient (visible, untouched) | ~2 % | 3–6 % |
| Live (focused or hovered) | ~6 % | 0–17 % |

It stops completely when the screen is off, the session is locked or the display is unplugged.

## FAQ

**How do I use my MacBook screen as a second monitor dashboard on macOS?**
Install Glanceify, keep the lid open next to your external display, and it fills the built-in screen automatically. Details in [Install](#install).

**Will it keep my Mac awake?**
Not by itself: Glanceify respects your macOS energy settings and stops when the screen sleeps. Pair it with `caffeinate -d` or your Energy settings if you want the display always on.

**Does it work with Claude Code?**
Yes. It reads Claude Code's local session registry and, with optional hooks, shows the latest tool call. Nothing leaves your Mac.

**Is it safe? Does it send my mail or messages anywhere?**
No. Everything is local. Mail shows only headers (never bodies), messages are read from local databases, and the optional AI copilot never sends anything on its own.

**Windows or Linux?**
A Windows edition is in progress. See the [roadmap](#roadmap).

**Why not just use Notification Center widgets or a screen saver?**
Widgets are tiny, static and per-app. Glanceify is a single, wallpaper-aware, full-screen layout with live agent, audio and hardware control that costs ≈2 % CPU.

## Roadmap

- [ ] Windows edition — in progress, already in daily use by many people; public release coming
- [ ] Optional keep-display-awake toggle
- [ ] Widget SDK for third-party cards
- [ ] More layouts and community templates
- [ ] English UI polish (Spanish and English supported today)

## Project structure

```
Sources/CBridge/      C/Obj-C shims for IOKit, SMC, CoreAudio, per-process network
Sources/Glanceify/    App, Core, Window, Layout, Metrics, Planner, Agents, Messages, Mail, Media, Widgets, Settings
Resources/            Info.plist, fonts, layout templates
scripts/              build-app.sh, SMC helper
assets/               Icon and screenshots
site/                 Landing page generator
```

Deep dive (Spanish): [docs/REFERENCE.es.md](docs/REFERENCE.es.md) · Lyrics engine: [docs/LYRICS.md](docs/LYRICS.md).

## Contributing

Issues and pull requests are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md). Please read [SECURITY.md](SECURITY.md) before reporting a vulnerability.

## Author

Created by **[Barclay Leach](https://barclayleach.com)**, founder of [Cernext](https://cernextec.com). Released under the [MIT License](LICENSE).

<sub>Keywords: macOS dashboard, MacBook second screen, use MacBook display as secondary monitor, clamshell alternative, lid open external monitor, always-on display, Liquid Glass widgets, SwiftUI dashboard, AI agent monitor, Claude Code monitor, per-app volume mixer macOS, menu bar app, open source, Tahoe.</sub>
