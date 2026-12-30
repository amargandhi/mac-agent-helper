#!/bin/zsh
# The same as `MacAgentHelper uninstall`, for when the app is there but its command is not.
exec /bin/zsh -f "${0:A:h:h}/packaging/uninstall.sh" "$@"
