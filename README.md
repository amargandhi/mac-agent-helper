# Mac Agent Helper

Created by [@amargandhi](https://github.com/amargandhi)

**One helper for all your coding agents.**

Mac Agent Helper is a menu bar app for managing your AI accounts across one or more Macs. See how much weekly allowance each account has left and when it resets without opening a web browser.

Search across Claude Code, Codex and Antigravity chats from one place. Compare models, trace tokens back to specific projects, find failed runs and back up all your chats.

You can keep your Mac awake during long runs and route selected agent traffic through your own VPN without affecting the rest of your Mac.

[Download DMG](https://github.com/amargandhi/mac-agent-helper/releases/latest/download/Mac-Agent-Helper.dmg) · [Website](https://amargandhi.github.io/mac-agent-helper/) · [MIT Licence](LICENSE)

## Requirements and install

Requires an Apple silicon Mac on macOS 26+ with at least one of Claude Code, Codex or Antigravity installed. Open the DMG, open the app and click Install.

## Commands

Installed at `~/.local/bin/MacAgentHelper` for people and agents.

| Task | Command |
|---|---|
| Attention needed now | `MacAgentHelper show` |
| Limits and resets | `MacAgentHelper show usage` |
| Show account limits as JSON | `MacAgentHelper show usage --json` |
| Active Macs | `MacAgentHelper show macs` |
| Search past chats | `MacAgentHelper find "caption import"` |
| Guided set-up | `MacAgentHelper setup guide` |

## Design

The [menu bar app](Sources/AgentHelperApp) and [CLI](Sources/agentbar) share a single [local helper](Sources/agent-helperd) over a [Unix socket](Sources/HelperServer) so both read the same state, while checks on other Macs run over SSH with no extra listening port.

Live Watch shows agent and system activity. Any cost figures shown are list-price estimates, not bills.

## History, backups and sharing

Signed-in command line tools check limits without sending a prompt, and any secrets in your chats can end up in the search index.

Backups are off by default, and you can optionally relay them through another Mac when your backup drive is offline.

Sharing whole unredacted chats is a separate option that is off by default, needs a person at both Macs to enable it and leaves existing copies in place after you disable it.

## Build

Needs Xcode 26 or later.

```sh
git clone https://github.com/amargandhi/mac-agent-helper.git
cd mac-agent-helper
tools/bundle.sh
```

Open the app in `dist`.

## Documentation

[Guide](GUIDE.md) · [Agent functions](docs/AGENT-FUNCTIONS.md) · [Contract](docs/CONTRACT.md) · [Runbook](docs/RUNBOOK.md) · [Privacy](PRIVACY.md) · [Security](SECURITY.md) · [Contributing](CONTRIBUTING.md)

## Credits and licence

The menu bar panel follows the layout of [CodexBar](https://github.com/steipete/CodexBar) by Peter Steinberger. See [ThirdPartyNotices.md](ThirdPartyNotices.md) and [LICENSE](LICENSE). Not made, checked or endorsed by Anthropic, OpenAI, Google or Apple.
