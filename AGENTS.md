# Working on Mac Agent Helper

Read [the contract](docs/CONTRACT.md) and `Sources/HelperCore/*.swift` first.

## Map
- HelperCore defines paths, models, wire format, services and shared storage. ConfigStore alone writes the settings.
- agent-helperd owns the state and runs the kits. HelperServer handles the local socket. AppUI, AgentHelperApp and agentbar only talk to it.
- UsageKit, MacKit and PowerKit look after accounts, Macs and keeping awake. StorageKit, SyncKit, BackupKit and HistoryKit look after chats. ProxyKit runs the VPN, and `Engine/tunnel` holds the source of its WireGuard program, with its own USE.md and SECURITY.md.
- Tests mirror the targets. `packaging/agent` holds the files the app offers to agents. See [the runbook](docs/RUNBOOK.md).

## Build and check
Use macOS 26 or later on Apple silicon with Swift 6.2 or later. Give builds that run at the same time their own scratch folders.

```zsh
swift build -j 4 --scratch-path .scratch/usage/out --target UsageKit
tools/test.sh --filter UsageKitTests
tools/test.sh --packaging-only
tools/test.sh
```

Use Swift Testing, temporary homes and `AGENTHELPER_HOME`. Keep real homes, drives, settings, background jobs and network settings out of tests. Never install as part of a build or a test.

## Rules
- Send one request and one answer per socket connection. Check freshness and health separately. Unknown is never zero, idle or healthy.
- Return the agreed exit code. Say what failed and how to fix it. Never swallow an error. Use plain UK English.
- Quote outside text after `Text.safe`. Keep it out of next steps, hooks and notification titles.
- Never inspect, copy or log passwords, tokens, keys, auth files, secrets, settings env or mcpServers values.
- From the Claude desktop app, only the chat numbers in its chat files and the names of the folders they are in, to tell which account a chat belongs to. If you import old limits, also the past limit readings kept by that app and by CodexBar.
- Never overwrite or delete a person's files. Set originals aside and read copies back. Leave actions that only a person may take to a person.
- SSH uses BatchMode, a connection timeout and normal host key checks. Forward only once.
- Never sign with somebody's certificate, install, publish or release unless they ask for exactly that. Releases are made by the maintainer, outside this repository.
- Keep real names, paths, addresses, chat text and logos out of code, tests and pictures.
