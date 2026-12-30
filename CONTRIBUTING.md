# Contributing to Mac Agent Helper

Fixes, clear bug reports and wording improvements are welcome.

## Before you start

Open an issue first for anything larger than a small fix to confirm it fits the project.

Changes written with an agent are welcome. Review them yourself before submitting and state what you verified.

## Build and test

Requirements: Apple silicon Mac, macOS 26 and Xcode 26 or later.

```zsh
swift build -j 4
tools/test.sh --filter HelperCoreTests
tools/test.sh --packaging-only
tools/test.sh
```

Keep all tests isolated to temporary directories with synthetic data. Never touch a real home folder, drive, account, setting or background job.

See [AGENTS.md](AGENTS.md) for the codebase map and [docs/CONTRACT.md](docs/CONTRACT.md) for CLI commands, outputs and rules.

## Project rules

- Never read, copy, print or log passwords, tokens or keys.
- From the Claude desktop app, read only chat numbers and their folder names to match accounts, plus past limit readings only when the user imports old limits (the same applies to CodexBar).
- Never overwrite or delete a user's file; set it aside and read a copy back before counting it.
- Keep unknown values as unknown; never show them as zero, idle or healthy.
- State clearly what failed and how to put it right.
- Use plain UK English in short sentences.
- Use neutral symbols; do not add third-party logos.
- Ask before adding any new dependency.

## Submitting changes

Keep each pull request focused on one change. Explain what changed, why and which tests you ran. Leave personal names, paths, addresses and chat text out of code, tests and screenshots.

By submitting a contribution, you agree that it is published under the [MIT licence](LICENSE).
