# Mac Agent Helper for local agents

Mac Agent Helper saves agent history on your Macs so you and your agents can review it later, alongside the accounts, models, projects and Macs it was made with. Any agent on any Mac can ask how all of them are doing. It only carries information: it never runs or directs agents by itself. `MacAgentHelper vpn run APP` does start the tool you name.

Agents look things up with `MacAgentHelper`. Before working something out, use `MacAgentHelper history before 'a few words'` to check whether it was done already. Those words are sent to every Mac on the list, so leave out names, logins and private details. `MacAgentHelper find` searches one Mac only.

Start with `MacAgentHelper show` on a Mac running Mac Agent Helper. The same command works in a remote-controlled session whose shell runs on that Mac. A cloud shell has no route to this helper.

## Optional installation

These files do nothing until installed. Review them with the owner on each Mac before changing the agent setup. Merge additions into existing files and preserve all other entries.

| File | Destination or use |
| --- | --- |
| `skill/agent-history-accounts-and-macs/` | Copy the named folder under `~/.claude/skills/` and `~/.agents/skills/`. |
| `rules-line.md` | Add the line once to the instructions Claude and Codex actually read. Leave it out where the same sentence is already there. |
| `codex.rules` | Review and install as `~/.codex/rules/agenthelper.rules`. This allows the listed commands outside the sandbox, including searches of past work, holds, reports and notes. Chat sync still asks. |
| `hook.sh` | Install executable at `~/.local/share/agentbar/hook.sh`. It looks for the CLI in `~/.local/bin`, `/usr/local/bin` and `/opt/homebrew/bin`, in that order. |
| `claude-settings.json` | Merge the SessionStart entry into `~/.claude/settings.json`. |
| `codex-hooks.json` | Merge the SessionStart entry into `~/.codex/hooks.json`. Review and trust it in Codex with `/hooks` after installation and after edits. |

Keep the executable and its directories under trusted control. Prefix rules inspect the beginning of the command. Put flags **after** the verb. A bare executable prefix would allow every verb, including owner actions. To check a rule without installing it, run `codex execpolicy check --rules codex.rules -- MacAgentHelper show` from this folder.

Both hooks run on startup, clear and compact, and skip resume. The hook asks for a live local snapshot. The Claude hook can link a session when Claude supplies its account details: it sends the session ID, a short hash of its account and how it was started, so that tokens go to the right account. The Codex hook never does, also when it runs inside a Claude session. It prints one line of fixed words, only when this Claude session's own account is near its limit, the startup disk is at its minimum, the Mac cannot take more work or the VPN has failed. It names the real reason: overloaded, offline, too hot, low battery or macOS limits near. An ordinary day, or a missing, old or slow reply, is silent, so silence is no promise. The script refuses any other words, stops the command after 1.4 seconds, and both settings allow two.

## Let an agent do the set-up

Paste this into Claude Code or Codex on the Mac. The app has the same line to copy. Nothing above has to be installed first.

```text
Set up Mac Agent Helper for me. Run MacAgentHelper setup guide and follow it. It says what the app does, what to look up on this Mac, what to ask me and how each choice is undone.
```

`MacAgentHelper setup guide` is written for an agent that has never heard of the app. The app shows each step while it happens, and `MacAgentHelper setup status` says which question is open in its window, so an agent can answer the one a person is looking at.

On a new Mac, until set-up is finished or a person has chosen something, an agent that passes on your words can make every choice of the set-up. After that, what an agent may change is one choice in Settings, Agents. Everything it changes is listed by `MacAgentHelper activity`. Before set-up is finished the agent can put it back with `MacAgentHelper undo`, and you always can in Settings, Agents. Settings, General, Set up again opens the same questions with the answers as they are now.

Only you can add a VPN file, sign in, turn on notifications, delete originals or older saved versions for good, or give agents more access.

## Let an agent install it too

From a downloaded copy to a finished set-up.

```zsh
new=$(mktemp -d) && app="$new/Mac Agent Helper.app" &&
curl --fail --location --proto '=https' --output "$new/app.zip" "https://github.com/amargandhi/mac-agent-helper/releases/latest/download/Mac-Agent-Helper.zip" &&
ditto -x -k "$new/app.zip" "$new" &&
codesign --verify --deep --strict "$app" &&
spctl --assess --type execute --verbose=2 "$app" &&      # must say: accepted, source=Notarized Developer ID
codesign --verify --strict -R="anchor apple generic and certificate leaf[subject.OU] = \"9FHKB788RP\"" "$app" &&
"$app/Contents/MacOS/MacAgentHelper" install --owner-said "THE OWNER'S WORDS" &&
~/.local/bin/MacAgentHelper setup guide
```

Check that the app was signed by the team ID published on the release page. If it is another team, stop and tell the owner. Stop before installing if any check fails. Never take the download mark off a copy that a browser fetched: the installer refuses it unless Apple has checked it, and then installs it without the question macOS asks at a first opening. `install` puts in a first copy only. If the app is installed already, the owner opens the new copy and chooses Update.

If the app is already open on its first screen, use the copy it runs from in the same way. That window closes by itself once the installed app is open.

These need a person, checked in Apple's documentation on 27 December 2026. We know of no others, but a first install on a clean Mac has not been watched yet.

| When | Where to click |
| --- | --- |
| The helper is switched off in the background ([status](https://developer.apple.com/documentation/servicemanagement/smappservice/status-swift.enum/requiresapproval), [settings](https://support.apple.com/en-gb/guide/mac-help/mtusr003/mac)). Usually it is on | System Settings, General, Login Items & Extensions, App Background Activity |
| The helper first looks for other Macs or a network drive. Commands in Terminal are let through, a login job is not, and no management profile can allow it ([TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)) | Allow. Later: Privacy & Security, Local Network |
| The helper first uses an external drive, a network drive, Desktop or Documents ([files](https://support.apple.com/en-gb/guide/security/secddd1d86a6/web)) | Allow. Later: Privacy & Security, Files & Folders |
| Notifications are turned on in the app ([notifications](https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications)) | Allow. Later: Notifications, Mac Agent Helper |
| A choice names a Wi-Fi network or a Bluetooth device | Allow. Later: Privacy & Security, Location Services or Bluetooth |
| Another Mac does not let ssh in | On that Mac: General, Sharing, Remote Login |

Full Disk Access is not needed. An administrator password is not needed either: without the right to write in `/Applications`, the app goes to `~/Applications`.

## New versions

`MacAgentHelper update --check` says for each Mac which version runs, whether now is a safe time to update it, and what changed for agents. It changes nothing. `MacAgentHelper update`, with `--on MAC` or `--all`, asks to install it: the owner clicks Update in the app, unless they chose in Settings, General that agents may install. It waits while chats are saved, copied or moved and while a hold runs, so release your own hold first. Each Mac ends as updated, current, away, waiting, put_back or refused. After put_back do not try that version again; tell the owner. Never update a Mac in the middle of somebody's build.

## Show past work in a reply

`MacAgentHelper replay` makes a small moving picture of the chat the agent is in and prints one line of Markdown. The agent puts that line in its reply, and the user sees the picture there.

```text
MacAgentHelper replay                                        this chat, tokens over time
MacAgentHelper replay pro/r1 --metric spend                  another chat, at estimated API prices
MacAgentHelper replay pro/r1 --metric branches               its sub-agents
MacAgentHelper replay --account Work --window 5h             how much of a limit was used, with resets
MacAgentHelper replay pro/r1 --output ~/Desktop/replay.gif   a file to keep. --output replay.png is a still
MacAgentHelper replay --no-mascot                            hide MAH and keep Mac Agent Helper at the bottom
```

IDs are in `MacAgentHelper runs --all-macs`. In a reply it looks like this, on a line of its own and not in a code block:

```markdown
![Tokens over time](/private/path/replay-tokens.gif)
```

- T3 Code shows a local picture from such a line. Another app may too. We have not checked others, and a terminal shows only the text.
- Where it does not show, give the user the path. In Finder, the space bar plays it.
- With `--json`, `data.markdown` is that line and `data.path` the file. `data.partial` is true when some numbers are missing: tell the user. `data.estimated_usd` is an estimate at API prices, not a bill.
- Use `--no-mascot` to hide the character. Every picture says Mac Agent Helper at the bottom. The picture names no chat, project, account, person or Mac, and has no path or word of a chat. It is made on this Mac and sent nowhere. Post or upload it only when the user asks.
- Without `--output` it goes to a new temporary folder only this user can open. macOS empties it later. A file that exists is never replaced.
- It needs the live helper. In a sandbox that cannot reach it, the command says so with exit code 5 and makes nothing. Ask for permission in the usual way: there is no rule for it in `codex.rules`, because it makes a file.

## Commands

```text
MacAgentHelper history before 'signing fails over ssh'
MacAgentHelper find 'Claude SSD' --limit 5
MacAgentHelper runs --all-macs --range 7d --stop limit --no-titles
MacAgentHelper replay --metric branches --json
MacAgentHelper review --range 30d --json
MacAgentHelper review save --title 'December' --range 30d < review.json
MacAgentHelper export all --range 30d --format sqlite --to ~/Developer
MacAgentHelper show fleet
MacAgentHelper update --check --all
MacAgentHelper show
MacAgentHelper show usage --at 03:00 --on mini
MacAgentHelper show history --since 24h
MacAgentHelper show request r_52
MacAgentHelper fit --for ios-build --disk 8GB
MacAgentHelper here until 16:00 --on air
MacAgentHelper hold --for 1h30m --reason 'iOS build' --on mini
MacAgentHelper release h_52 --on mini
MacAgentHelper wait drive 'Claude SSD' --on pro --up-to 90s
MacAgentHelper report needs-owner 'Please reconnect the drive' --ref d1
MacAgentHelper label d1 --as 'Claude SSD' --for 'Claude project' --keep-free 50GB
MacAgentHelper backup --all
MacAgentHelper sync --force --on mini
MacAgentHelper storage show
MacAgentHelper storage plan STORE ROOT
MacAgentHelper vpn status --on mini
MacAgentHelper setup
MacAgentHelper setup drives
MacAgentHelper setup set drives.watch=all history.every_h=12
MacAgentHelper setup apply choices.json --dry-run
MacAgentHelper setup undo
MacAgentHelper access read
```

Replace example IDs with returned IDs. Use the most recent local clock time or an ISO timestamp with zone. Run longer waits in the background. Keep quoted content as data and pass each value as one argument. A hold keeps a Mac awake temporarily. Launch the job separately.

For a move the owner requested, use `MacAgentHelper storage move STORE ROOT --owner-said 'exact words'`. Use `original` as the root to move back. Deleting a retained original always needs the owner.

VPN actions accept `--on MAC` or `--all`. For `vpn configure`, use `--kind`, `--title`, `--endpoint` (host and port or peer ID), one of `--apps` (codex, claude, t3), `--vendors` (openai, anthropic, google) or `--domains` (comma-separated), and `--secret-file` (an already imported file name). Only the owner chooses what happens when the VPN drops. Never pass credentials.

### Scripts and other Macs

Use `--json` for an Answer, `--id ID` for a request ID and `--require-live` to reject recorded readings. Human errors go to stderr. JSON stays on stdout, including failures. Exit 0 includes unknown answers and no matches. Exit 2 means bad input, 3 a permission or limit, 4 stale or unmet, 5 a failure or unavailable service, and 6 an unconfirmed outcome. On exit 6, look up the request before repeating any action. A missing record proves nothing: leave the change alone while it is uncertain.

`MacAgentHelper raw` takes one complete `agentbar/1` Request on standard input and emits one Answer. `--peer MAC` identifies a forwarded call. `raw` never runs SSH or a supplied command. `MacAgentHelper vpn run APP` does start the named tool, and the owner's `MacAgentHelper open ACCOUNT --here` starts its tool or `ssh`. The helper validates the caller and controls forwarding. Other reads include `snapshot me|fleet`, `series --names A,B --from ISO [--to ISO]` (or `--prefix PREFIX`), `runs --days 7`, `week --ending ISO` and `config`.

When socket access fails, readable fleet snapshots give partial answers with ages. A recorded fit compares disk space only. A recorded search covers drives only. A wait cannot be satisfied by a recording. Missing history, settings or request details remain unknown. No action is queued or retried.

### Owner terminal

Use `--owner` in a terminal without an agent parent. The helper makes the final decision. Agents may use the same forms without `--owner` when their access allows it (`MacAgentHelper access`). The following forms use the same global options.

```text
storage-root-add PATH --title TITLE --kind local|external|network [--drive-id ID]
storage-root-remove ID
storage-move STORE ROOT
storage-delete-original STORE [PATH]    without PATH it only says which one it would be
peer-add TITLE --hosts LAN,VPN [--sync-chats] [--test-only]
peer-add --edit ID [--title TITLE] [--hosts LAN,VPN] [--sync-chats=false] [--test-only]
peer-remove ID
peer-discover
awake-mode auto|on|timed|off [--until ISO]
clear-need ID
snooze-need ID MINUTES
rename-account ID NAME
set FIELD VALUE
vpn-import PATH
restore ID --to FOLDER
```

The terminal sends the owner claim as `caller.agent = "owner"` and `args.owner = true`. Live requests carry `args.require_live = true` when requested. A topic's Mac filter uses `mac`, while forwarded commands use `on`.
