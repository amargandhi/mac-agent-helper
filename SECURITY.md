# Security

## Report a problem

Do not post security problems, exploit details, keys, tokens or chat text in a public issue.

Once GitHub Private Vulnerability Reporting is enabled on the published repository, report security problems privately from the repository’s **Security → Advisories** page. If private reporting is not enabled yet, open a brief public issue asking the maintainer for a private channel without posting any technical details, keys, tokens or chat text.

When reporting privately, say what happens, how to repeat it, the app version and your macOS version. Never send a real key, token or chat.

This is a small spare-time project. There is no reward and no promised time. Only the newest release gets fixes.

## What matters most

- The app reading, showing or sending a password, token or key.
- An agent or another Mac doing what only a person may do.
- A chat or file lost, overwritten or sent somewhere not chosen.
- The installer or an update taking an app that is not ours.
- Text from a chat, drive or project passed on as an instruction.

## How it is built

It runs as you, with no administrator rights. It answers through a socket in your own folder, unreachable from the network. Only while the VPN is on does it also open a port for this Mac alone.

Other Macs reach it only through your SSH (home network first, or Tailscale fallback using the same SSH user, key and known host identity). **Live Watch** also runs strictly over SSH while you keep it open — there is no extra listening port or custom network protocol.

Temporary Bonjour visibility (**Show this Mac** in Find nearby Macs) publishes only a short-lived random code (`_mah-pair._tcp`, up to 2 minutes) pointing to Remote Login on port 22 without opening a listener. Setup still verifies the Mac’s hardware identity over your own SSH with normal host-key checks.

Optional chat sharing between Macs is off by default and requires explicit opt-in by a person on both Macs, rechecked live over SSH before and during copying. Optional iCloud status notes are encrypted before leaving the Mac with a Keychain key exchanged and verified back over SSH, rotated if a Mac is removed.

Published releases are signed with a Developer ID and checked by Apple. Updates require a signed `appcast.xml` feed naming this bundle identifier, a matching Ed25519 signature and exact length on the download, the same Apple signing team on the app and its nested commands, and Apple notarisation. Automatic updates and agent-installed updates are both off by default and person-only to turn on. Self-built copies without a configured feed and key make no update checks.

To check a downloaded release:

```sh
codesign --verify --deep --strict "/Applications/Mac Agent Helper.app"
spctl --assess --type execute --verbose=2 "/Applications/Mac Agent Helper.app"
```

The second command should say `source=Notarized Developer ID`.

## What it does not promise

- **Agent limits are a helper rule, not a sandbox**: the choice of what agents may do limits what `MacAgentHelper` and its helper do for them. A program that runs as your macOS user can still read and change your files itself.
- **Update feed freeze resistance**: the signed update feed (`appcast.xml`) has no expiry date. Someone able to block or replay GitHub’s response could keep a Mac from seeing a newer version, though they cannot downgrade a Mac or install an altered or differently signed app.
- **Unredacted shared chats**: if you opt into optional chat sharing between Macs, chat files are copied whole as they are (including anything pasted into them), and copies already made stay until deleted by hand.
