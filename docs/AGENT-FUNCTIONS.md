# What a person can do in the app, and what an agent can do with `MacAgentHelper`

Every row was checked against the verbs the app sends and the table in `Sources/HelperCore/SetupAccess.swift`. The level is the lowest at which an agent may do it. The owner chooses the level under Settings, Agents. `Person` means only a person can.

## Projects, chats and names

| In the app | Command for an agent | Level |
|---|---|---|
| See tokens, estimate and time of each project | `MacAgentHelper projects [--range 30d]`, `MacAgentHelper usage --by project` | Read only |
| See the chats of a project | `MacAgentHelper projects chats PROJECT` | Read only |
| See which chats are in no project | `MacAgentHelper projects unsorted [--limit N] [--after MARK]` | Read only |
| Make a project, with folders and chats | `MacAgentHelper projects make NAME [--folders A,B] [--chats ID,ID]` | Run tasks |
| Put chats or folders in a project, or take them out | `MacAgentHelper projects put CHAT … --into PROJECT`, `--out` | Run tasks |
| Rename a project, give it a colour or symbol | `MacAgentHelper projects rename`, `projects look`, `name project` | Run tasks |
| Join, archive and restore projects | `MacAgentHelper projects join`, `archive`, `restore` | Run tasks |
| Make or end a rule | `MacAgentHelper projects rule`, `rule-end` | Run tasks |
| See first what would change | add `--dry-run` | Read only |
| See who changed what, and why. Undo it | `MacAgentHelper projects log`, `projects undo [ID]` | Read only, Run tasks |
| Undo or replace what a person chose | none: a person's choice stays | Person |
| Rename a drive | `MacAgentHelper name drive`, or `label` with a purpose and a minimum | Existing permissions |
| Rename a chat, or give it its first title back | `MacAgentHelper name chat ID "NAME"`, `--first` | Run tasks |
| Rename an account or a Mac | `MacAgentHelper name account`, `MacAgentHelper name mac` | Manage |

## Accounts, usage and models

| In the app | Command for an agent | Level |
|---|---|---|
| Limits, resets, pace and past weeks | `MacAgentHelper show limits`, `limits --periods`, `show capacity` | Read only |
| Tokens by account, Mac, model, app, project, chat or day | `MacAgentHelper usage --by …` | Read only |
| A year of days: total, days with use, runs, busiest day, months | `MacAgentHelper usage year [2026]` | Read only |
| Open an account in a terminal | `MacAgentHelper open ACCOUNT` gives the command; only a person's request opens a window | Read only |
| Check limits more or less often, more Claude folders | `MacAgentHelper setup set accounts.check_every_min`, `accounts.folders` | Manage |
| Terminal that accounts open in | `MacAgentHelper setup set accounts.terminal` | Existing permissions |
| Sign in, sign out | none | Person |
| Prices: see, set, undo, update by themselves | `MacAgentHelper catalogue show`, `set`, `undo`, `auto` | Read only, Existing permissions, Manage |
| Accept a price that moved a lot | none | Person |
| Save a replay of a chat: tokens, estimated price or sub-agents over time | `MacAgentHelper replay [MAC/RUN] [--metric tokens\|spend\|branches] [--output FILE] [--no-mascot]` makes a new file on this Mac and gives the line that shows it in a reply. The choices about replays in Settings are for the app's own buttons, and this command does not read them | Read only |
| Save a replay of a limit | `MacAgentHelper replay --account NAME [--window 5h] [--range 7d] [--no-mascot]` | Read only |
| Compare models, look for old settings | `MacAgentHelper show change`, `changes`, `setup scan`, `switch` | Read only |

## Macs, drives and speed

| In the app | Command for an agent | Level |
|---|---|---|
| State, load, room and versions of every Mac | `MacAgentHelper show fleet`, `show macs`, `show macs MAC` (every reading of one Mac), `show apps`, `fit` | Read only |
| Add or look for a Mac | `MacAgentHelper peer-add`, `peer-discover` with `--owner-said` | Existing permissions, with the owner's words |
| Remove a Mac | `MacAgentHelper peer-remove` | Manage |
| Share names and readings between Macs now | `MacAgentHelper sync` | Run tasks |
| Share chats between Macs | Only the owner turns it on, on each Mac. To suggest it: `setup set macs.share_chats=on --ask`. To turn it off: `setup set macs.share_chats=off` | Off: Manage |
| How often chats are shared | `setup set macs.share_every_min=MINUTES` | Manage |
| Watch a drive, keep space free | `MacAgentHelper setup set drives.watch`, `drives.keep_free_gb` | Manage |
| Test the internet, a Mac or a drive | `MacAgentHelper speed test …` | Run tasks |

## Saved history and storage

| In the app | Command for an agent | Level |
|---|---|---|
| Search chats, ask whether it was done before | `MacAgentHelper find`, `history before` | Read only |
| Save now, on one Mac or all | `MacAgentHelper backup [--all]` | Run tasks |
| Pause or go on | `MacAgentHelper backup --pause`, `--resume` | Manage |
| Turn saving on, choose what, how much and when | `MacAgentHelper setup set history.on` and the other `history.` fields | Manage |
| Choose where it is saved | `MacAgentHelper setup set history.place` with `--owner-said` | Existing permissions, with the owner's words |
| Save everything (level All) | none | Person |
| Bring a saved copy back | `MacAgentHelper restore COPY --folder NEW` | Run tasks |
| Remove expired versions, or choose after how many days | none | Person |
| Move a chat folder to another drive | `MacAgentHelper storage plan`, `storage move` with `--owner-said` | Read only, Existing permissions with the owner's words |
| Delete the original after a move | none | Person |

## Keep awake, VPN and the menu

| In the app | Command for an agent | Level |
|---|---|---|
| Keep a Mac awake for a job, end it | `MacAgentHelper hold`, `release`, `awake start`, `awake end` | Run tasks |
| Add a rule, or change or remove your own | `MacAgentHelper awake rule add`, `awake rule …` | Run tasks |
| Mode, battery, screen, pausing all rules, and rules someone else made | `MacAgentHelper awake …`, `setup set awake.…` | Manage |
| Turn the VPN on or off, choose its kind and server | `MacAgentHelper vpn on`, `off`, `configure` | Existing permissions |
| Choose individual apps, websites and browsers for the VPN | `MacAgentHelper vpn app`, `vpn site`, `vpn only`, `setup set vpn.through`, `vpn.sites`, `vpn.browsers_off` | Run tasks |
| Choose by group of apps or by provider | `MacAgentHelper setup set vpn.apps`, `vpn.vendors` | Existing permissions |
| Add a VPN file, or let traffic go direct when it drops | none | Person |
| What the menu shows, its order, size, colours, icon and graph | `MacAgentHelper setup set menubar.…`, `catalogue set` with `panel` | Existing permissions |

## Requests, reviews and settings

| In the app | Command for an agent | Level |
|---|---|---|
| See what waits for the owner | `MacAgentHelper show needs` | Read only |
| Finish, snooze or bring back a request | `MacAgentHelper clear-need`, `snooze-need`, `undo-need` | Manage |
| Make, save and read a review; export the figures | `MacAgentHelper review`, `review save`, `reviews`, `export` | Read only, Run tasks |
| Look back: what got done, where tokens went, chats that went in circles, a new model | `MacAgentHelper review done`, `tokens`, `circles`, `model` | Read only |
| Look back: what the owner keeps typing | `MacAgentHelper review again`, on that Mac and not over SSH | Read only |
| Copy the request for an agent | `--ask` on any of these | Read only |
| Answer a finding | `MacAgentHelper review answer` with `--owner-said` | Run tasks, with the owner's words |
| Delete a review or bring it back | none | Person |
| Read and change settings, undo a change | `MacAgentHelper setup`, `setup set FIELD=VALUE`, `setup undo` | the level of each field |
| Notifications | `MacAgentHelper setup set notify.on=on --ask`: the app then asks the person | Run tasks |
| Raise what agents may do | none. An agent can only lower it | Person |
| Open at login, macOS permissions, remove the app | none: macOS asks the person | Person |

## What stays with a person, and why

Signing in, keys and VPN files; what cannot be undone (deleting originals, expired versions, reviews, the app); raising what agents may do; and a project choice a person made. Everything else in the app has a command.
