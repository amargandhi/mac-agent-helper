#!/bin/sh
# Apps may start this without the owner's PATH. Nothing but one line of known words may reach a session.
exec </dev/null 2>/dev/null
# Who starts it is in the entry that runs it, never in the environment: one tool can be started inside the other.
case "$1" in claude|codex) ;; *) set -- none ;; esac
# agentbar is the first name of the same command. A Mac with an earlier version has only that.
for cli in "$HOME/.local/bin/MacAgentHelper" "$HOME/.local/bin/agentbar" /usr/local/bin/MacAgentHelper /usr/local/bin/agentbar /opt/homebrew/bin/MacAgentHelper /opt/homebrew/bin/agentbar; do
    [ -x "$cli" ] || continue
    line=$(/usr/bin/timeout -f -s KILL 1.4 "$cli" show --hook "$1") || exit 0
    case "$line" in
        *'
'*) exit 0 ;;
    esac
    item='(check account limits|low disk space|Mac overloaded|Mac offline|Mac too hot|low battery|macOS limits near|Mac unavailable|VPN failed)'
    if printf '%s\n' "$line" | LC_ALL=C /usr/bin/grep -Eqx "Mac Agent Helper · (check account limits · (MacAgentHelper|agentbar) show usage|$item( · $item){0,3} · run (MacAgentHelper|agentbar) show)"; then
        printf '%s\n' "$line"
    fi
    exit 0
done
exit 0
