# AI Meter

Track Codex, Antigravity, and GitHub Copilot quotas, reset times, and your DeepSeek balance from the macOS menu bar.

Show one or two services. Pin a service or choose **Auto** to follow recent usage. Click a reading for details.

<img src="assets/codex.png" width="336" alt="Codex 5-hour and weekly quotas with reset times"> <img src="assets/antigravity.png" width="336" alt="Antigravity quotas by model group">

More screenshots: [Copilot](assets/copilot.png) · [DeepSeek](assets/deepseek.png) · [Settings](assets/settings.png)

## Install from source

Requires macOS 13+ and Swift 6+ (`xcode-select --install`).

```sh
./scripts/build.sh
mkdir -p ~/Applications
ditto "dist/AI Meter.app" "$HOME/Applications/AI Meter.app"
open "$HOME/Applications/AI Meter.app"
```

Sign in with `codex login`, `agy`, or `gh auth login`. For DeepSeek, add an API key in **Settings → Services → DeepSeek** or set `DEEPSEEK_API_KEY`.

Run tests with `./scripts/test.sh`.
