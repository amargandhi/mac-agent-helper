# Helping with Mac Agent Helper

This is a small project made for fun, so answers may take a while. Fixes, clear bug reports and better words are all welcome.

## Before you start

For anything bigger than a fix, open an issue first. That saves you writing something that does not fit.

Changes written with an agent are fine. Read them yourself before you send them, and say what you checked.

## Build and test

You need Apple silicon, macOS 26 and Xcode 26 or later. There is nothing else to install.

```zsh
swift build -j 4
tools/test.sh --filter HelperCoreTests
tools/test.sh --packaging-only
tools/test.sh
```

Tests use temporary folders and made-up data. Keep it that way. A test must never touch a real home folder, drive, account, setting or background job.

[AGENTS.md](AGENTS.md) has the map of the code. [docs/CONTRACT.md](docs/CONTRACT.md) has the commands, their answers and the rules behind them.

## What a change should keep

- Never read, copy, print or log passwords, tokens or keys.
- Of the Claude desktop app's data only the chat IDs are read. Nothing more.
- Never overwrite or delete somebody's file. Set it aside, and read a copy back before it counts.
- Unknown is unknown. Never show it as zero, idle or fine.
- Say what failed and how to put it right.
- Use plain UK English in short sentences.
- Use neutral symbols. Do not add anybody's logo.
- Do not add a dependency without asking first.

## Sending it

Make one pull request for one thing. Say what changed, why, and which tests you ran. Leave your own names, paths, addresses and chat text out of code, tests and pictures.

By sending a change you agree that it is published under the [MIT licence](LICENSE).
