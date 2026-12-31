# Mac Agent Helper runbook

## Checking other provider limits

Open **Providers → Limits → Other provider limits**. The Mac beside each entry is where the reading came from. Use Refresh to check again. The normal schedule follows the account check interval. Manual retries share a 30-second cooldown. The menu shows a current overall percentage where available, otherwise the window with the highest usage. The full view shows each reported window and reset.

| Product | Where the helper looks |
| --- | --- |
| Grok Build | T3 Code’s Grok Build limits, or the Grok CLI’s plan from `grok usage --json` |
| Meta Muse Code | T3 Code’s Muse limits, or `muse usage --json` on a CLI that advertises usage |
| GitHub Copilot | T3 Code’s monthly allowances |
| OpenCode | T3 Code’s reported OpenCode Go windows |

For [T3 Code](https://github.com/pingdotgg/t3code/blob/main/docs/user/usage.md), check **Settings → Providers → Show in Usage** on the Mac doing the work. Some plans only report after you use the provider. `t3 usage limits` shows the cached results. Signing in to the Grok Build editor does not establish the CLI’s sign-in. The helper never starts a login. It checks for the usage subcommand before asking the [Grok](https://github.com/steipete/CodexBar/blob/main/docs/grok.md) or [Muse](https://github.com/steipete/CodexBar/blob/main/docs/muse.md) CLI. A missing answer stays unknown.

`MacAgentHelper show usage --json` includes current windows under `data.providerLimits` when a tool is detected. The same Mac can have several T3 accounts. Their numbers distinguish rows within a single reading and do not identify people across refreshes. These limits are separate from chat token and cost totals. Readings over 30 minutes old, past reset or from an offline Mac stay out of the live percentages.

## Build and verify

Use Apple silicon, macOS 26 or later and Xcode with Swift 6.2 or later. Run from the repository root. The command team must supply `packaging/agent`. A missing resource stops the build before it replaces a bundle.

`AppIconIdea` in `packaging/Info.plist` names the app icon in `packaging/icons`. `python3 packaging/icons/draw.py` draws it, the menu bar icon and the few icons that are ours. The rest are Apple's. `tools/bundle.sh` compiles it with Xcode's Icon Composer tools and makes the older `.icns` from the same drawing.

```zsh
tools/test.sh --packaging-only
tools/test.sh
tools/bundle.sh --scratch-path .scratch/packaging/out
codesign --verify --deep --strict 'dist/Mac Agent Helper.app'
```

`tools/test.sh` runs the packaging checks and the main Swift tests. `--packaging-only` uses a temporary Swift package with three test executables. It checks linked arm64 builds, signatures, privacy strings, the icon, resources and the LaunchAgent. Lifecycle tests replace launchctl, open and SSH with simulations and use a stand-in for the installed command. They run rsync locally. They cannot validate real permissions or a running helper.

`SCRATCH_PATH` overrides the Swift build folder for the project. The bundle flag takes precedence. Caches and temporary files use `.scratch/packaging`. The bundle contains release builds without separate debug symbols. Version 1.0.0 uses the UTC build minute as its build number.

With the owner's approval, the bundle script selects the first valid Apple Development identity, signs the two nested commands then the app with hardened runtime and no timestamp. It warns and signs ad hoc when no identity is available, and stops if the search itself fails. Use `--ad-hoc` for a local build check without looking up identities. No Developer ID signing, notarisation or publication takes place. `tools/inputs.sh` lists the agent files the app must carry. Anything else in `packaging/agent` is named and left out. An earlier build in `dist` that was changed by hand stops the build.

`tools/rbuild.sh HOST NAME build|test` compiles on another Mac in `~/AgentHelperBuild/NAME`. It sends only the files in `tools/inputs.sh` and checks them there. It deletes nothing: a file there that is no longer in the source, or that somebody edited there, moves to `set-aside` in that folder. It runs no tests on a Mac whose desktop is signed in while macOS is stuck on permissions, because a test's first window would then end that sign-in and stop the installed helper: answer the permission question on that Mac's screen, or restart it.

## Install or update

The app carries its own installer in `Contents/Resources/install`. Opening a copy that is not the installed one offers to install it. These run the same steps. The stages, results and exit codes are under "Installing" in [the contract](CONTRACT.md).

```zsh
tools/install.sh                     # builds if the sources are newer, installs here, opens after a first install
tools/install.sh --on mini           # the same, on another Mac
MacAgentHelper install --on mini --owner   # run in your own Terminal: sends the app installed here, then adds that Mac to the list
MacAgentHelper install                     # checks this Mac's app, job and link and repairs them
```

Add `--open` to open the menu, `--json` for one line per stage, or `--replace-newer` to go back to an older build. If a move, backup or sync is running, the installer waits 20 seconds, then leaves the current version alone. It closes the menu bar app and opens it again if it was open. The same healthy build is not installed twice. Use the signed-in account, with `AGENTHELPER_HOME` unset.

A copy that macOS marked as downloaded is installed only if it is a release that Apple checked. Any other is refused. The mark is never taken off the download.

An update has to be signed by the same team as the installed copy, for the app and both programs in it. A development build and a Developer ID release of one team can replace each other. A copy that was signed without a certificate can be installed and removed, but not updated: remove it, then install the next one. Settings, chats and saved chats stay. Only the packaging tests skip this, by a line in their own copy of `service.sh`.

`tools/check-mac.sh before`, `started` and `back` say pass or fail for each thing that matters around a switch, and end with 1 if anything failed. They only read, and print no names or settings. Add `--on mini` for another Mac, `--app APP` for the copy that is meant, and `--saved FOLDER` to compare with a `config.json` and `helper.sqlite` saved on that Mac before the switch. Make the database copy with `.backup` in `sqlite3`.

Use an existing SSH alias or host with a trusted host key and working non-interactive access. The desktop session must be signed in on the target. Remote installation sends only the app to a temporary folder and runs the installer inside it there, so a lost connection does not stop it half way. The remote Mac needs no build tools. Remote installs open the menu only with `--open`, or if it was open before.

The installer uses `/Applications` when writable, otherwise `~/Applications`. Updates follow the existing copy. The command links are `~/.local/bin/MacAgentHelper` and `~/.local/bin/agentbar`, the first name, which keeps working. Both lead to the same program. An unrelated command under either name, a login job that differs from the one we write, a helper started by hand or a second app stops installation. It never edits shell profiles. For peer calls, check that a non-interactive SSH session can find the command, for example

```zsh
ssh -o BatchMode=yes -o ConnectTimeout=10 mini 'command -v MacAgentHelper || command -v agentbar'
```

The per-user job is `~/Library/LaunchAgents/com.agenthelper.helper.plist`. It starts at login, stays alive and uses Interactive scheduling so holds and queries get prompt replies. Installation verifies the staged copy, boots out any old job, switches the files, bootstraps the job in the user's GUI domain and waits for a complete answer from the running helper. A recorded answer does not count. A program that says nothing for 30 seconds is stopped, and counts as a failed start. A failed start triggers rollback, and the earlier helper has to answer too. If it does not, `.restart-needed` in the data folder makes the next run try again. One previous app is kept at `~/Library/Application Support/AgentHelper/previous.app`. Installing the same build again keeps that copy.

The app file was called `Agent Helper.app` before it was renamed. Installing over it leaves only `Mac Agent Helper.app`, in the same folder, with the job and the command links moved to it. Identifiers, the data folder and `agentbar` keep their names. Macs can be updated one at a time. If an install is interrupted, run it again. It first restores the earlier copy from its hidden `.agenthelper-new` folder beside the app, then starts afresh. Do not delete that folder by hand. Folders the installer makes are listed in `.install.folders` in the data folder until it finishes. It clears only those and names any others it finds.

## Permissions and identity

The process accessing the drives is normally `agent-helperd`. Launchd starts it directly. The menu bar app and CLI send requests through a socket. macOS privacy controls (TCC) assess the responsible code for the actual access. A successful test from Terminal or SSH does not establish that the background job has permission.

The app identifier is `com.agenthelper.app`. The helper has its own signed identifier `com.agenthelper.helper` and an embedded `__TEXT,__info_plist` with the same usage descriptions. Keep the installation path, signing team and identifiers consistent across updates. Ad hoc signatures can change with every build and permissions may need granting again.

The job's `AssociatedBundleIdentifiers` lists the app. Apple documents this for [Login Items association](https://developer.apple.com/documentation/servicemanagement/updating-helper-executables-from-earlier-versions-of-macos) and [local network attribution](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy). The app must be known to Launch Services and share the helper's signing team for reliable grouping. Open the installed app once on each Mac. The association grants no file access. [File access attribution](https://developer.apple.com/forums/thread/702907) depends on whether macOS can identify the responsible app. Check the name macOS shows, which may be Mac Agent Helper or the helper itself.

- In System Settings, check General → Login Items & Extensions for background activity.
- Under Privacy & Security, check Files & Folders for network and removable volumes, Desktop and Documents as needed. Check Local Network for peer discovery over `_ssh._tcp`, temporary opt-in Bonjour visibility over `_mah-pair._tcp` (Find nearby Macs, short-lived random code pointing to Remote Login with no listening port, 2-minute expiry) and connections to the UNAS.
- Live Watch streams strictly over SSH while open (no separate listening port or QUIC transport). Optional iCloud status is off by default, carries only encrypted status notes (no chats) and requires the menu bar app to be open to move sealed files to and from iCloud Drive. Optional chat sharing is separate from backup, off by default and requires live mutual opt-in over SSH; shared chat files are copied unredacted and already-made copies stay if sharing is later switched off.
- Exercise access through the running helper on each Mac, then repeat after an update. Check a real reading, its timestamp and any refusal. No Apple Events permission is requested.

## Diagnose and recover

```zsh
plutil -lint "$HOME/Library/LaunchAgents/com.agenthelper.helper.plist"
launchctl print "gui/$(id -u)/com.agenthelper.helper" >/dev/null
~/.local/bin/MacAgentHelper show
~/.local/bin/MacAgentHelper show storage
```

If no reply arrives, check background activity and the local `helper.err.log` and `helper.out.log` under `~/Library/Application Support/AgentHelper/logs`. Each time the helper starts, either log over 10 MB is renamed with `.1` at the end, replacing any older `.1` file, and a fresh log begins. Keep logs private. If the socket path exceeds 103 UTF-8 bytes, HelperClient cannot connect. Fix the cause and rerun the installer. If rollback itself fails, preserve the staging folder reported by the installer.

To reinstall the previous build, verify the saved copy and pass it to the same local installer. This rotates the backup again. If an interrupted update has to be settled first and that changes the saved copy, it stops so you can check which version you are going back to. It leaves configuration and databases in place. A build from before the rename goes back as `Agent Helper.app`. Check data format compatibility before downgrading.

```zsh
old="$HOME/Library/Application Support/AgentHelper/previous.app"
codesign --verify --deep --strict "$old" && packaging/deploy.sh "$old" yes
```

## Remove locally

Return moved stores to their original locations first. Then either choose Remove in Settings, General, or quit the menu app and run `MacAgentHelper uninstall` in a window of Terminal, iTerm or Ghostty on that Mac. Both run `Contents/Resources/install/uninstall.sh` in the app, so nothing else is needed. `tools/uninstall.sh` runs the same script from this folder.

Only a person can do this. The script asks the helper who started it, and the helper goes by the programs above it: that window, or the app's own button. An agent is refused at every level, also with the owner's words. So is another Mac. This is a rule, not a wall: a program that runs as you can still delete files itself. Only the helper's clear yes counts. If the installed version is too old to answer, or is broken, the script changes nothing, whoever runs it, and lists the steps for a person to do by hand. A removal that was cut off starts the helper again and asks it again.

It removes the app under either name. It expects `MacAgentHelper --json snapshot me` to return the contract's complete live Answer with `data.storage.stores`. It also reads the storage records on disk, before the VPN goes off and again once the helper has stopped. It stops for a redirected store, a move in progress, a stale reading or an unrecognised reply. It stops if the menu bar app is open, unless that app started it, or if the helper is not using the settings saved on this Mac. `--force` skips only that safeguard. It can leave chats dependent on a disconnected drive, without automatic recovery.

The helper must accept `MacAgentHelper vpn off` before removal proceeds. If that fails, removal stops with the command's own exit status. For exit 6, check the request it names first. Otherwise restore the running helper and try again. A removal that was interrupted can simply be run again. Removal boots out the job and removes the installed app, link and plist. It keeps the entire data folder, including the previous copy, and leaves chat stores where they are. With `--settings-too`, or the second button in the app, the settings, the history and the previous copy go to the Trash together. Copies of chats, files set aside for you and VPN keys stay, and so do the settings while chats are on another drive. Instructions added for agents are not removed: take them out first in Settings, Agents.
