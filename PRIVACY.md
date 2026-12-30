# Privacy

There is no account, no server of ours, no tracking and no crash reports sent.

## What it reads on your Mac

- Chats and use records of Claude Code, Codex, Antigravity and other coding tools in their own folders.
- From the Claude desktop app, only the chat numbers in its chat files and the names of the folders they are in, to tell which account a chat belongs to. If you import old limits, also the past limit readings kept by that app and by CodexBar.
- Account name, plan and limits, by starting the `claude`, `codex` and `agy` commands you already have and asking them, without sending a prompt.
- Running agents, processor, memory, drives, displays, network and power.
- Plain host aliases from `~/.ssh/config` whose resolved addresses are on private/home, Tailscale or `.local` networks (never public internet servers).
- If Tailscale is installed, the local `tailscale status --json` output, keeping only node IDs for your added Macs and discarding other people’s names and email addresses.
- Only if you set a Keep awake rule that names one: the current Wi-Fi network name (which asks macOS for Location permission and does not store where you are) or whether a named Bluetooth device is connected (without connecting to it).
- To look for old settings: the instructions, skills and settings files of your agents (skipping `env`, `mcpServers` and login values).

The app uses your tools’ existing sign-ins. Anything pasted into a chat, including passwords or keys, can become part of the text it reads, indexes or copies.

## What it keeps on your Mac

The helper keeps settings, readings and reviews in `~/Library/Application Support/AgentHelper`. Its local search database can contain readable prompts and replies even when chat backup is off. It also makes daily recovery copies of settings and records. The app stores preferences and unfinished setup answers in macOS preferences. If the helper has to recover your settings from a daily copy, it switches off chat sharing, notifications, update checks, automatic installation and installation by agents. If the helper has to recover permissions or saved choices in its database, it can also pause backups, switch off iCloud status and reduce agents to Read only. Review these choices in Settings after recovery.

If you share chats between your Macs, this Mac also keeps a small index for each Mac you share with, so its chats can be found while it is away. Each shared index holds short titles, words and their positions. This Mac removes the index when it learns that sharing has ended. If a Mac is offline, that can take time. What an agent says you asked for is kept there too, with no end date. Live Watch samples stay in memory only while the Live Watch window is open and are discarded when you close it.

Saving chats (backup) is off until you switch it on: on this Mac, in a folder you choose, or both. While a chosen drive is offline, copies wait on this Mac. If you use a cloud folder, its provider has them. The app warns you.

For backups you choose how much is saved. All keeps files as they are, including attached files, pasted text and any passwords in them. Core and Light leave out logins and keys they recognise, but can miss some. Pictures are saved at every level unless you exclude them.

You or an agent can save a small moving or still picture of a task or a limit, drawn on this Mac as a file. It holds only numbers and times, with no chat text, title, project, account or Mac name, and the app does not send it anywhere; where it goes after that is up to you.

A VPN file’s key and the key for optional iCloud status are kept in your Keychain.

## What goes to your other Macs

Only to Macs you added, over your own SSH (home network first, with optional Tailscale fallback):

1. Readings, limits and token counts; names of accounts, projects and drives; names you gave to chats; what agents report or ask you; and — only while you open and start **Live Watch** — live activity, resource and optional temperature/sensor readings over SSH (discarded when you close the window).
2. When you or an agent asks whether something was done before, the search words go to all added Macs. A search of one named Mac goes to that Mac. Chat titles and short excerpts come back. Neither side keeps them.
3. Chat titles, when you view another Mac’s chats in the app.
4. **Backup carry vs optional chat sharing**:
   - **Backup carry**: Saved chat backups travel through another Mac over SSH only if you switch on sending copies through another Mac while a chosen drive is offline. They can wait on both Macs until the drive is connected again.
   - **Optional chat sharing**: Separate from backup and **off by default** on every Mac and for every added Mac. A person must explicitly switch it on for each Mac on both sides, and consent is confirmed live over SSH before and during copying (saved settings from earlier versions or cached status readings do not grant permission, and agents cannot turn it on).
   - **Unredacted copies**: Unlike Core and Light backups, chat sharing copies chat files whole as they are — including anything typed or pasted into a chat (such as passwords or keys), tool output and pictures. Login files, settings files, databases and names such as `.env` are skipped, not text inside chats.
   - **Who can read them and what stays**: Shared chats go to the shared library folder you choose (if that is on a network drive, anyone who can open that drive can read them) and to/from the Macs you opted in with. Turning sharing off on either Mac stops new copies and drops unfinished part-files, **but copies already made stay**, and clearing chats on one Mac does not clear copies already shared to another Mac or shared drive. Delete those copies by hand from the shared folder if you no longer want them.
5. Only with optional iCloud status on: its encryption key (verified back over SSH before acceptance) and a hashed code that shows whether both Macs use the same Apple Account.

## What leaves your Macs

The app and the tools it starts can use these services. Your chosen backup and sharing locations can also send data off this Mac, as described above.

1. Local network lookups for Macs that allow SSH (`_ssh._tcp`); when you opt in to **Show this Mac** in Find nearby Macs, a temporary Bonjour signpost (`_mah-pair._tcp`) announcing a random code for up to 2 minutes (pointing to Remote Login on port 22, opening no listening port, with no Mac name, account or key in the label, resolving to this Mac’s `.local` hostname); SSH connections to private/home, Tailscale or `.local` hosts in your SSH settings or Macs you added; and local `tailscale` status checks when Tailscale is installed.
2. Two public price lists, from the LiteLLM project on `raw.githubusercontent.com` and from `models.dev`, sending nothing about you. This can be switched off.
3. Public provider status summaries (such as `status.claude.com`, `status.openai.com`, `www.githubstatus.com` and other listed providers) when you open an account’s menu or Providers in the app, at most every 10 minutes, over this Mac’s own connection with no cookies, login or identifier. On by default; can be switched off.
4. The published source includes the GitHub update feed. The helper checks for a new version daily by default, including in copies you build yourself, and retries failed checks. You can turn these checks off. Manual checks and downloads also contact GitHub (`github.com` or `*.githubusercontent.com`). The helper sends no login or cookies. Automatic installation is off by default. Copies without a configured feed and key make no update requests.
5. `claude`, `codex` and `agy` talk to their makers as they always do.
6. Only when the VPN is on or you test it: the VPN server you chose, and brief requests to `cloudflare.com`, the makers’ own sites and, during a test, the websites you chose, to check the IP address and country.
7. Only when you ask: an internet speed test with macOS’s own `networkQuality` tool, which uses Apple’s servers, and a connection test to `github.com` with `MacAgentHelper can`.
8. Only when switched on (off by default): optional iCloud status, one small sealed status note about each Mac in your iCloud Drive, encrypted by the helper before it leaves (the menu bar app carries the sealed files without holding the key). It carries no chats, titles, folders or addresses. Removing a Mac rotates the key before writing again; switching it off deletes this Mac’s note.
9. If you use GitHub’s own `gh` command: once a day, and on request from you or an agent, it asks GitHub what your account can do in repositories your chats worked in or that were asked about. It sends their names using its own sign-in, which the app never reads. When you check what came of your chats, it also looks up their pull requests.

Web servers see your internet address, as they do for any page you open.

## Agents

An agent can see search excerpts. A local agent can also request chat titles, excerpts from the first prompt and last reply, and examples of things you typed repeatedly. If the agent uses an online service, its provider may receive this text.

You or an agent can export activity records, including project names and, on request locally, chat titles. Exported files stay where you save them. A cloud service may copy them if you choose a synced folder.

You choose in Settings, Agents what agents may do (Read only, Run tasks or Manage). An agent can lower its access level, never raise it. Person-only actions — including uninstalling, importing a VPN file, VPN drop-blocking, permanent deletions, turning on notifications, opting into chat sharing, automatic updates and allowing agent-installed updates — always require a person. This is a rule the helper keeps, not a wall: a program that runs as you can still read and change your files itself.

## Remove

On each Mac, in this order:

1. In the main window under History, History Settings, clear saved chats you no longer want. Delete them from Recently deleted too: they stay there for 30 days, or for good if you remove the app.
2. If you used optional chat sharing, turn it off on each Mac and delete any already-shared copies by hand from your shared chat folder or drive.
3. Switch off iCloud status under Connections, which deletes this Mac’s note. In Settings, Agents, remove what was added for your agents.
4. In Settings, General, choose Remove and move settings to the Bin. Readings and the search index go too.

Removal can leave macOS preferences, unfinished setup answers and files set aside during repairs. Damaged databases and their journals may still contain chat text. Files in the Bin remain readable until you empty it.

Your chats, saved backups, shared chat copies and copies waiting for a drive stay. Some may be in `~/Library/Application Support/AgentHelper`: check before you delete that folder. The keys stay in Keychain Access, as Mac Agent Helper VPN and Mac Agent Helper Mailbox.
