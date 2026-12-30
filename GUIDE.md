# Mac Agent Helper Guide

Practical use after installation. See [README.md](README.md) for an overview and download steps.

Languages: English, Simplified Chinese and Japanese. Without an administrator, it installs in your home `Applications` folder. CLI path: `~/.local/bin/MacAgentHelper`.

## Setup and consent

On first start, macOS asks once to open the app and notes background use. Change any set-up choice later in Settings.

Backup, optional chat sharing, VPN, iCloud status, automatic updates and agent-installed updates are all off by default.

For agent-guided set-up, paste into Claude Code or Codex:

```
Set up Mac Agent Helper for me. Run MacAgentHelper setup guide and follow it. It says what the app does, what to look up on this Mac, what to ask me and how each choice is undone.
```

## Permissions and agent access

macOS may ask for local network, folder or drive access; say no to anything unneeded. A Keep awake Wi-Fi rule needs Location permission without storing location.

In **Settings, Agents**, pick **Read only**, **Run tasks** or **Manage**; agents can lower their level, never raise it. The helper enforces person-only actions (uninstalling, VPN import, permanent deletions, notifications, chat sharing, automatic updates, agent-installed updates), not a macOS sandbox. See [docs/AGENT-FUNCTIONS.md](docs/AGENT-FUNCTIONS.md).

## Backups and chat sharing

- **Saving chats (backup)** saves this Mac's chats to a chosen folder or drive (All, Core or Light) and can relay waiting copies via another Mac over SSH while a drive is offline.
- **Optional chat sharing** is separate and off by default. A person must opt in on both Macs (confirmed live over SSH). It copies whole chats without redaction and keeps existing copies if turned off. Read [PRIVACY.md](PRIVACY.md) first.

## Other Macs over SSH

Macs connect over SSH with your existing host names and keys (home network first, optional Tailscale fallback) and no extra listening port. **Live Watch** streams over SSH while open. Add Macs in Settings.

Without SSH, optional **iCloud status** keeps one small encrypted note per Mac in iCloud Drive, without chats, titles, folders or addresses.

## Updates

The app checks GitHub daily (including source builds with the supplied feed) and retries failures. Turn checks off or click **Check Now** in **Settings, General**, or **Update** in the menu.

Automatic updates pause during chat saves, copies, moves or agent wake holds, and never retry rolled-back builds. Agents can run `MacAgentHelper update --check` or request `MacAgentHelper update`, waiting for your click unless allowed.

Updates require a matching signed feed, Ed25519 signature, Apple signing team and Apple notarisation. Settings, history, saved chats and the previous version stay for rollback. Self-built copies without a feed and key make no requests.

## Removal

Move relocated chats back in Settings, remove agent additions in **Settings, Agents**, then choose **Settings, General, Remove** (person-only). This removes the app, background helper and command. A second button moves settings, readings and the search index to the Bin. Chats, saved chats, shared copies, waiting drive copies and Keychain keys stay; see [PRIVACY.md](PRIVACY.md).

## Help

Open issues at https://github.com/amargandhi/mac-agent-helper/issues without chat text, account names or keys. Report security problems via [SECURITY.md](SECURITY.md).
