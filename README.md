# Antigravity Quota Bar (macOS Menu Bar App)

Native SwiftUI + AppKit macOS menu bar utility (`LSUIElement`) that tracks your **Google Antigravity** quota and token consumption in real time from local session transcripts (`~/.gemini/antigravity-cli/brain` & `~/.gemini/antigravity/brain`).

## Features
- **Top Menu Bar Status Icon:** Color-coded status icon (`Green` / `Orange` / `Red`) + live `5h Quota %`, `Weekly %`, `5h Turns`, or `Icon Only`.
- **5-Hour Rolling Window & Countdown:** Tracks rolling 5-hour AI turns & tokens with live countdown until the oldest slot rolls off.
- **7-Day Weekly & 24h Breakdown:** Tracks prompts, turns, uncached input tokens, output tokens, and prompt-cache efficiency (`cache_read_tokens` hit %).
- **Per-Model & Active Session Split:** Separates interactive sessions from background subagents / 24/7 Moomoo Overseer runs.
- **One-Click `/quota` Launcher:** Copies `/quota` and opens `agy` in Terminal to inspect server-side subscription credits anytime.
- **Zero Idle CPU:** Caches parsed transcript stats by `(path, size, mtime)` and refreshes lightweight deltas every 15s.

## Build & Install
See [INSTALL.md](INSTALL.md).

```bash
./build.sh   # builds and installs to ~/Applications
```
