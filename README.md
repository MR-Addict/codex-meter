# AI Meter

A lightweight macOS menu bar app for monitoring AI coding tool usage limits and reset times.

## Supported tools

- **OpenAI Codex** (`codex` CLI)
- **Google Antigravity** (`agy` CLI)
- **GitHub Copilot** (`gh` CLI)
- **DeepSeek** (API key stored in Settings or provided via `DEEPSEEK_API_KEY`)

Choose **Single** or **Dual** in Settings. Each position can show a fixed service or automatically follow recent consumption. Auto keeps busy services in place and preserves the last display while idle. Click either readout to open its details. Switching tabs (`⌘1`, `⌘2`, …) only changes the popover.

Codex and Antigravity show the 5-hour quota whenever available, then Weekly. A warning next to the percentage means the weekly limit is exhausted. Antigravity follows the most recently used model group. The green activity dot expires after five minutes.

## Screenshots

| Codex | Antigravity | Copilot |
| --- | --- | --- |
| ![AI Meter showing Codex quota](assets/codex.png) | ![AI Meter showing Antigravity quota](assets/antigravity.png) | ![AI Meter showing Copilot quota](assets/copilot.png) |

## Requirements

- macOS 13+
- Swift 6+ (`xcode-select --install`)
- At least one supported CLI signed in (`codex login`, `agy`, or `gh auth login`)

## Build & install

```sh
./scripts/build.sh
mkdir -p ~/Applications
cp -R "dist/AI Meter.app" ~/Applications/
open ~/Applications/"AI Meter.app"
```

## Test

```sh
./scripts/test.sh
```
