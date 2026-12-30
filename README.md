# Mac Agent Helper

Keep and search your coding agents’ history on each of your Macs.

A menu bar app and a command called `MacAgentHelper`.

## What it does

1. History: reads chats Claude Code, Codex and Antigravity leave on each Mac. Search them, and save backup copies in a folder you choose.
2. Fleet and Live Watch: any agent on any of your Macs can ask with `MacAgentHelper` what was done before and how the Macs are now. Open **Live Watch** in the app to stream live per-Mac activity and agent state over SSH while you look.
3. Accounts: how much of each limit is used and when it resets, by account and Mac, with a record over time.

Extras: keep a Mac awake while agents work, free space on drives, a VPN for chosen apps with your own VPN file, and optional encrypted iCloud status notes when Macs cannot reach each other over SSH.

It never starts or directs agents by itself. It is not a bill or an exact meter: costs are estimates at list prices.

Needs: Apple silicon Mac, macOS 26 or later, and at least one of Claude Code, Codex or Antigravity. One Mac is enough. No administrator is needed: without one, it goes in your home Applications folder. Languages: English, Simplified Chinese, Japanese.

## Download

When a release is published, download `Mac-Agent-Helper.dmg` from https://github.com/amargandhi/mac-agent-helper/releases, or build it yourself below.

Open the disk image, open the app in it and press Install. The app puts itself in Applications, so dragging is not needed. macOS asks once whether to open a downloaded app and tells you it can run in the background.

## First start

A short set-up asks what you want. Change anything later in Settings.

Saving chats (backup), optional chat sharing between Macs, the VPN, iCloud status, automatic updates and agent-installed updates are all off by default until you switch them on. macOS may ask for access to the local network and folders or drives you choose. Say no to anything you do not need.

Backup and optional chat sharing are separate:
- **Saving chats (backup)** saves this Mac’s own chats to a folder or drive you choose (with All, Core or Light levels) and can optionally carry waiting copies through another Mac over SSH while a drive is offline.
- **Optional chat sharing between Macs** is off by default on every Mac and for every added Mac. It requires a person to opt in on both Macs (confirmed live over SSH), copies chat files whole without redaction, and leaves copies already made in place if you later turn sharing off. See [PRIVACY.md](PRIVACY.md) before turning it on.

An agent can do the set-up. Paste into Claude Code or Codex:

```
Set up Mac Agent Helper for me. Run MacAgentHelper setup guide and follow it. It says what the app does, what to look up on this Mac, what to ask me and how each choice is undone.
```

## Ask your agents

- `MacAgentHelper show`: what needs attention now
- `MacAgentHelper find "caption import"`: past chats
- `MacAgentHelper history before "a few words"`: was this done already
- `MacAgentHelper show usage`: limits and resets
- `MacAgentHelper show macs`: which Macs are working
- `MacAgentHelper usage --by account`: tokens by account

The command is in `~/.local/bin`. If Terminal does not find it, use `~/.local/bin/MacAgentHelper`.

You choose what agents may do in Settings, Agents (Read only, Run tasks or Manage). An agent can lower its access level, never raise it. Person-only actions — including uninstalling, importing a VPN file, permanent deletions, turning on notifications, opting into chat sharing, automatic updates and allowing agent-installed updates — always require a person. This is a rule the helper enforces, not a macOS sandbox.

## Your other Macs

Over SSH with the names and keys you already use (home network first, with optional Tailscale fallback). No pairing server and no extra listening port — Live Watch also runs strictly over SSH while you keep it open.

Add a Mac in Settings, use **Find nearby Macs** (temporary opt-in Bonjour visibility with a short-lived random code that hides after two minutes, opens no listening port and still verifies the Mac over your own SSH), or run `MacAgentHelper install --on mini --owner` in your own Terminal, where `mini` is a name ssh already knows.

When Macs cannot reach each other over SSH, optional **iCloud status** (off by default) keeps one small encrypted status note per Mac in your iCloud Drive — no chats, titles, folders or addresses.

## Update

The helper checks GitHub daily by default and retries failed checks. This also applies to copies built from this source with its supplied feed. You can turn checks off in Settings, General. Use **Update** in the menu or **Check Now** in Settings, General when available.

**Update automatically** and **Allow agents to install updates** are both off by default and person-only to turn on. Automatic updates wait while chats are being saved, copied or moved and while an agent holds the Mac awake, and never retry a build that had to be rolled back. Agents can check with `MacAgentHelper update --check` or request `MacAgentHelper update`, which waits for your click unless you explicitly allow agent-installed updates.

A new version is only accepted when the signed feed, Ed25519 signature, Apple signing team and Apple notarisation all match. Settings, history and saved chats stay, and the previous version is kept for rollback. Self-built copies without a configured update feed and key make no update requests.

## Remove

If you moved chats to another drive, move them back in Settings first. Take out what was added for your agents in Settings, Agents. Then use Settings, General, Remove.

It removes the app, its background helper and the command. Your chats, saved chats, shared chat copies and settings stay. A second button also moves settings, readings and the search index to the Bin. Saved chats, shared chat copies, copies waiting for a drive and keys in your Keychain stay either way. [PRIVACY.md](PRIVACY.md) says where they are. Only a person can do this, not an agent.

## Build it yourself

Needs Xcode 26 or later.

```sh
git clone https://github.com/amargandhi/mac-agent-helper.git
cd mac-agent-helper
tools/bundle.sh
```

Then open the app in `dist`.

## Help

Open an issue at https://github.com/amargandhi/mac-agent-helper/issues without chat text, account names or keys.

Runbook: [docs/RUNBOOK.md](docs/RUNBOOK.md). Security problems: [SECURITY.md](SECURITY.md). What it reads: [PRIVACY.md](PRIVACY.md).

## Thanks and licence

The menu bar panel follows the layout of [CodexBar](https://github.com/steipete/CodexBar) by Peter Steinberger. Notices: [ThirdPartyNotices.md](ThirdPartyNotices.md). Licence: MIT, in [LICENSE](LICENSE).

Not made, checked or endorsed by Anthropic, OpenAI, Google or Apple. Claude, Codex, Antigravity, Mac and other names belong to their owners and are used only to say what the app works with.
