#!/bin/zsh
set -euo pipefail
# Takes the app, its helper, its login job and the MacAgentHelper command away, under both of its names. Chats, saved chats and settings stay.
# The app, `MacAgentHelper uninstall` and tools/uninstall.sh all run this. The helper has to say that a person is asking.
source "${0:A:h}/service.sh"
path=(/usr/bin /bin /usr/sbin /sbin $path)      # macOS's own tools, whatever else is installed
force=0
settingsToo=0
vpnSeconds=90       # the VPN and the Trash can take longer than an answer
for option in "$@"; do
    case $option in
        --force) force=1 ;;                 # also when chats were moved to another drive and are still there
        --settings-too) settingsToo=1 ;;    # settings and history go to the Trash
        *) fail 'Usage: uninstall.sh [--force] [--settings-too]' ;;
    esac
done

# The storage records on disk. Unlike the helper's list they name every store ever moved, and nothing can change them once the helper has stopped.
stores_home() {
    if [[ -e $data/helper.sqlite ]]; then
        sqlite3 -readonly -bail -cmd '.timeout 5000' "$data/helper.sqlite" "SELECT v FROM kv WHERE k LIKE 'storage/%'" 2>/dev/null | jq -e -s '
            all(.[]; type == "object" and .rootID == null and .standIn == null and .move.ready != true and .move.switching != true)' >/dev/null 2>&1 ||
            return 1
    fi
    if [[ -e $data/config.json ]]; then
        jq -e '(.storeRoots // {}) | all(.[]; . == null)' "$data/config.json" >/dev/null 2>&1 || return 1
    fi
}
# Only a live, complete answer with an explicit list can clear the storage check, together with the records on disk.
stores_clear() {
    ask "$cli" --json snapshot me || return 1
    print -r -- "$REPLY" | jq -e -s '
        length == 1 and (.[0] |
            .schema == "agentbar/1" and .outcome == "complete" and .error == null and
            .data.state == "live" and (.data.storage.stores | type == "array" and
            all(.[]; .phase == "original" and .rootID == null))
        )' >/dev/null 2>&1 && stores_home
}
# Switching the VPN off makes the helper save its settings. One that never read the saved ones would write over them.
# Whatever both of them have must be the same. A setting only one of them has belongs to another version.
settings_match() {
    [[ -e $data/config.json ]] || return 0
    ask "$cli" --json config || return 1
    print -r -- "$REPLY" | jq -e --slurpfile saved "$data/config.json" '
        def agree($a; $b): all($a | keys[]; . as $k | ($b | has($k) | not) or $a[$k] == $b[$k]);
        .outcome == "complete" and .error == null and ($saved | length) == 1 and (.data | type) == "object" and .data.macID == $saved[0].macID
            and agree(.data | del(.proxy); $saved[0]) and agree(.data.proxy // {}; $saved[0].proxy // {})' >/dev/null 2>&1
}
# The switch as it is saved. It has to be off, or a later install would turn the VPN on again.
vpn_saved_off() { [[ ! -e $data/config.json ]] || jq -e '(.proxy.enabled // false) == false' "$data/config.json" >/dev/null 2>&1; }
# Off already, on disk and in a live answer. Then the helper is not asked to save anything.
vpn_is_off() {
    [[ -e $data/config.json ]] && vpn_saved_off && ask "$cli" --json snapshot me || return 1
    print -r -- "$REPLY" | jq -e -s '
        length == 1 and (.[0] | .outcome == "complete" and .error == null and .data.state == "live" and
            (.data.proxy.state == "off" or .data.proxy.state == "not_configured"))' >/dev/null 2>&1
}
away() {
    print -u2 'Warning: a store may still point to another drive, or its location could not be confirmed.'
    if (( force )); then return 0; fi
    return 1
}
check_menu() {
    local ids
    local -a others
    ids=$(open_copies "$installed") || { print -ru2 -- "$menuUnknown"; return 1; }
    others=(${(f)ids})
    others=(${others:#$PPID})       # the app that started this stays open, to say how it went
    (( ! $#others )) || { print -u2 'The menu bar app is open. Choose Quit in it, then try again.'; return 1; }
}
# The app, its job and its links are still the very ones that were checked at the start.
unchanged() {
    [[ $(identity "$installed") == "$(<"$work/app.id")" ]] && verified "$installed" &&
        as_it_was "$plist" "$work/old.plist" && as_it_was "$link" "$work/old.link" && as_it_was "$nameLink" "$work/old.name"
}
as_it_was() { if exists "$2"; then same "$1" "$2"; else ! exists "$1"; fi; }
# After the helper has stopped: start it again and say so. The reminder is written first, so the next run owes the start if this one fails.
turn_back() {
    local vpn='The VPN is off.'
    touch "$restartMark"
    rm -f "$removing"
    if ! is_our_job "$plist" || ! start_again; then
        print -u2 'The helper did not start again. Check Login Items, then run this again.'
    fi
    if ! vpn_saved_off; then vpn='The VPN is switched on.'; fi
    fail "$1 Nothing was removed. $vpn"
}
# Puts the job and the links back where nothing else has come.
put_back_files() {
    if [[ -f $work/old.plist ]]; then swap_in "$work/old.plist" "$plist" '' || true; fi
    if [[ -L $work/old.link ]]; then swap_in "$work/old.link" "$link" '' || true; fi
    if [[ -L $work/old.name ]]; then swap_in "$work/old.name" "$nameLink" '' || true; fi
}

# How a person removes a copy that cannot say who asks. $1 is what to try before that.
by_hand() {
    local item
    local -a steps
    if loaded; then steps+=("Run this in Terminal: launchctl bootout $domain/$label"); fi
    if [[ -n $installed ]]; then steps+=("Put this in the Trash: ${(V)installed}"); fi
    if exists "$plist" && is_our_job "$plist"; then steps+=("Put this in the Trash: ${(V)plist}"); fi
    for item in "$nameLink" "$link"; do if [[ -L $item ]] && is_template "$item"; then steps+=("Put this in the Trash: ${(V)item}"); fi; done
    warn "$1 By hand, for a person at this Mac:"
    warn '- If the app opens, move your chats back to their original folders on the Storage page, switch the VPN off, then quit the app.'
    for item in $steps; do warn "- $item"; done
    warn "Your chats and saved chats stay. So do your settings, in $data."
}
# Only a person may remove this. The helper tells who asks from the programs above this script, not from what they say.
# Nothing but its clear yes counts. An older version, a broken one and one that says nothing are all no.
check_person() {
    local rc=0
    within $askSeconds "$cli" uninstall --check >/dev/null 2>&1 || rc=$?
    case $rc in
        0) return 0 ;;
        3)  warn 'Only a person can remove Mac Agent Helper. Nothing was removed. In the app: Settings, General. Or run MacAgentHelper uninstall in a window of Terminal, iTerm or Ghostty on this Mac.'
            exit 3 ;;
        2)  warn 'This version is too old to say who is asking. Nothing was removed.'
            by_hand 'Update Mac Agent Helper, then remove it.' ;;
        124) warn "MacAgentHelper did not answer within $askSeconds seconds, so it was stopped. macOS may be holding it back. Nothing was removed."
            by_hand "Look for a question from macOS on this Mac's screen, then try again." ;;
        *)  warn 'The helper did not answer, so it could not say who is asking. Nothing was removed.'
            by_hand 'Start it in the menu bar app, then try again.' ;;
    esac
    exit 5
}
# A removal that was cut off has stopped the helper, and perhaps taken its job away. It starts again first, because only the helper can say who carries on.
wake_helper() {
    if ! loaded && [[ -e $removing || ( -e $restartMark && ! -e $plist ) ]]; then
        touch "$restartMark"
        if ! exists "$plist"; then
            write_agent "$work/new.plist"
            swap_in "$work/new.plist" "$plist" '' || fail 'Could not put the login job back. Try again in a moment. Nothing was removed.'
        fi
        start_again || warn 'The last removal was cut off, and the helper did not start again.'
    fi
    rm -f "$removing"
}
# What is still here afterwards, said from the settings as they were.
note_kept() {
    local place
    kept=('Your chats stay where they are.')
    for place in ${(f)"$(jq -r '.roots[]?.path | strings' "$data/config.json" 2>/dev/null)"}; do kept+=("Nothing was changed in ${(V)place}."); done
    if jq -e '.proxy.secretFile | strings' "$data/config.json" >/dev/null 2>&1; then kept+=('Your VPN key stays in the login keychain, as "Mac Agent Helper VPN".'); fi
}

# Settings to the Trash, by the command in the app that has just left its place, $1. What happened is in REPLY.
clear_settings() {
    local rc=0
    within $vpnSeconds "$1" uninstall --settings >/dev/null 2>&1 || rc=$?
    if (( rc == 0 )); then rm -f "$settingsMark"; else settle_settings; fi
    if (( rc == 0 )); then
        REPLY="Your settings and history are in the Trash. Anything else in $data stays."
    elif (( rc == 124 )); then
        REPLY="Putting your settings in the Trash took too long and was stopped. Look in $data and in the Trash."
    else
        REPLY="Your settings could not be put in the Trash. They stay in $data."
    fi
}
# A person asked for that and the run was cut off half way through it. They are whole again by now, and the app that can do it is still in its folder.
finish_settings() {
    local work
    (( settingsToo && settingsLeft )) && [[ -z $installed ]] && ! loaded && ! helper_runs || return 0
    for work in "$appFolder"/.agenthelper-done.*(N/U); do
        if ours "$work" && verified "$work/removed.app"; then
            stores_home || return 0
            clear_settings "$work/removed.app/Contents/MacOS/agentbar"
            finished=$REPLY
            return 0
        fi
    done
}
finished=''
select_app
if [[ -n $installed ]] && is_bundle "$installed" && ! is_signed "$installed"; then
    warn 'The app is damaged or was changed, so its answer about who is asking cannot be trusted. Nothing was removed.'
    by_hand 'Install Mac Agent Helper again, then remove it.'
    exit 5
fi
check_paths
if [[ -d $data ]]; then
    lock_install
    settingsLeft=0
    if [[ -f $settingsMark ]]; then settingsLeft=1; fi
    recover
    check_paths
    finish_settings
    tidy
fi
check_helper
if ! exists "$app" && ! exists "$plist" && ! exists "$link" && ! exists "$nameLink"; then
    rm -f "$removing" "$restartMark"
    if [[ -n $finished ]]; then print -r -- "$finished"; else print "Already removed. Data kept in $data."; fi
    exit 0
fi
if [[ -z $installed ]]; then
    warn 'The app is missing, so nothing can say who is asking or check the VPN. Nothing was removed.'
    by_hand 'Install it again, then remove it.'
    exit 1
fi
if [[ ! -d $data ]]; then
    mkdir -p "$data"
    lock_install
fi

# What is here now is what gets removed, and nothing that takes its place later.
work=''
clear_work() { if [[ -n $work && ! -e $work/removed.app ]]; then rm -rf "$work"; fi; }
trap clear_work EXIT
make_folder "$appFolder/.agenthelper-out"
work=$REPLY
print -r -- "$installed" > "$work/was"
identity "$installed" > "$work/app.id"
wake_helper
if exists "$plist"; then cp -pP "$plist" "$work/old.plist"; fi
if exists "$link"; then cp -pP "$link" "$work/old.link"; fi
if exists "$nameLink"; then cp -pP "$nameLink" "$work/old.name"; fi
check_paths
unchanged || fail 'The app, its login job or its command is changing. Try again in a moment. Nothing was removed.'

check_menu || fail 'Nothing was removed.'
check_person
stores_clear || away ||
    fail 'Nothing was removed. Move your chats back to their original folders first, on the Storage page. To leave them where they are, run MacAgentHelper uninstall --force.'
if ! vpn_is_off; then
    settings_match || fail 'The helper is not using the settings saved on this Mac. Restart it, then try again. Nothing was removed.'
    within $vpnSeconds "$cli" vpn off --owner >/dev/null || {
        rc=$?
        if (( rc == 124 )); then
            print -u2 "Removal stopped. MacAgentHelper did not switch the VPN off within $vpnSeconds seconds, so it was stopped. Look at the VPN in Mac Agent Helper, then try again."
            rc=5
        elif (( rc == 6 )); then
            print -u2 'Removal stopped. Check the VPN request before trying again.'
        elif (( rc == 3 )); then
            print -u2 'Removal stopped. Turn off the VPN in Mac Agent Helper, then quit the app and try again.'
        else
            print -u2 'Removal stopped. Confirm the VPN is off before trying again.'
        fi
        exit $rc
    }
fi
# With the VPN off, macOS may still ask this app about chosen websites. Only an administrator can put the old setting back, and nothing could once the app has gone.
if [[ -e $data/secrets/.vpn-desktop.json ]]; then
    within 170 "$cli" vpn restore --owner >/dev/null ||
        fail 'The old network setting was not put back, because macOS needs an administrator to allow it. Try again and allow it. Nothing was removed.'
fi
unchanged || fail 'The app, its login job or its command changed meanwhile and was left alone. Check it, then run this again. Nothing was removed.'
touch "$removing"
stop_agent || { rm -f "$removing"; fail 'Could not stop the helper. Check Login Items before trying again.'; }
# Nothing can move a store now. One that was switched while the VPN was being turned off shows up here.
stores_home || away || turn_back 'A store was moved to another drive meanwhile.'
vpn_saved_off || turn_back 'The VPN was switched on meanwhile.'
check_menu || turn_back 'The menu bar app was opened meanwhile.'
unchanged || turn_back 'The app, its login job or its command changed meanwhile and was left alone.'

# The job goes first, so nothing starts at the next login, and the app leaves its place in one step. Clearing up can then stop anywhere.
if ! swap_in '' "$plist" "$work/old.plist" || ! swap_in '' "$link" "$work/old.link" || ! swap_in '' "$nameLink" "$work/old.name"; then
    put_back_files
    turn_back 'The login job or the command could not be taken away.'
fi
# From here on a run that is cut off is finished by the next one, the settings as well.
if (( settingsToo )); then : > "$settingsMark"; fi
mv "$installed" "$work/removed.app" || { put_back_files; turn_back 'The app could not be taken away.'; }
if [[ $(identity "$work/removed.app") != "$(<"$work/app.id")" ]] || ! verified "$work/removed.app"; then
    put_back_files
    settle_removal "$work"
    fail "$installed changed meanwhile and was kept. Check it, then run this again."
fi
note_kept
retire "$work"
last=$appFolder/.agenthelper-done.${work:e}/removed.app/Contents/MacOS/agentbar
work=''
rm -f "$removing" "$restartMark"
if (( ! settingsToo )); then
    kept+=("Your settings and history stay in $data.")
elif ! stores_home; then
    rm -f "$settingsMark"
    kept+=("Your settings stay in $data, because they say where your chats were moved to.")
else
    clear_settings "$last"
    kept+=("$REPLY")
fi
tidy
print -rl -- 'Removed Mac Agent Helper.' $kept
