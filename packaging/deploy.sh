#!/bin/zsh
# Installs the app at $1 on this Mac. $2: yes opens it afterwards, no leaves it as it was, auto opens it only after a first install.
# Then options, see report_options in service.sh. The stages it reports are in docs/CONTRACT.md under "Installing".
set -euo pipefail
source "${0:A:h}/service.sh"
path=(/usr/bin /bin /usr/sbin /sbin $path)      # macOS's own tools, whatever else is installed
[[ $# -ge 2 && $2 == (yes|no|auto) ]] || { warn 'Usage: deploy.sh APP yes|no|auto [--json] [--replace-newer]'; exit 2; }
sourceApp=${1:a}
launch=$2
report_options "${@:3}"
umask 077

stage=''
opened=yes
firstTime=''
finish() {
    if [[ ! -d $app ]]; then use_app "$installed"; fi
    if (( reopen )) && [[ -d $app ]]; then open_app; fi
    if [[ -n $stage ]]; then rm -rf "$stage"; fi
    tidy
}
# A new instance, because the copy this runs from may be open too and macOS would bring that one forward instead.
open_app() {
    local -a page
    if [[ -n $firstTime ]]; then page=(--args --open setup); fi
    within $askSeconds open -n "$app" $page || opened=no
}
menuShut="The menu didn't open. Open Mac Agent Helper from "
# Reports a stage as failed and goes on.
report_failure() { ( broken "$1" "$2" ) || true; }
cut_off() { if [[ -z $problem ]]; then report_failure 'The installer was cut off. Run it again.' other; fi; }
# Ends a run in which nothing of the new copy is in place yet.
stopped() {
    trap '' INT TERM HUP
    cut_off
    leaving=1
    # Something else put the new app here already, and there is no room to go on. So the earlier one goes back, or this Mac is left with an app and a helper of two versions.
    if (( wayBack )) && [[ $problem == space ]]; then
        begin undo
        undoing=1
        wait_until_idle "$installed" || fail "$stillBusy" busy
        prepare_way_back || fail "Couldn't copy ${was:t}. Check free space." space
        put_all_back
        return 0
    fi
    finish
    if [[ $opened == no ]]; then warn "$menuShut${app:h}."; fi
    if (( undone )) && [[ ! -e $restartMark ]]; then total restored; else total unchanged; fi
}
trap 'exit 130' INT TERM HUP
# The same folder that a switch leaves behind, so an interruption is settled in the same way. Cloned files take no room.
prepare_way_back() {
    if [[ -n $stage ]]; then rm -rf "$stage" || return 1; stage=''; fi
    make_folder "$appFolder/.agenthelper-new"
    stage=$REPLY
    local copied
    mkdir "$stage/old" && cp -cRp "$was" "$stage/old/$wasName" && copied=$(seal "$stage/old/$wasName") && [[ ${copied##* } == ${wasSeal##* } ]] &&
        identity "$installed" > "$stage/next.id" && print -r -- "$installed" > "$stage/was-installed" || return 1
    if exists "$plist"; then cp -pP "$plist" "$stage/old.plist" && same "$plist" "$stage/old.plist" || return 1; fi
    if exists "$link"; then cp -pP "$link" "$stage/old.link" && same "$link" "$stage/old.link" || return 1; fi
    if [[ -e $restartMark ]] || loaded; then touch "$stage/was-running" || return 1; fi
    touch "$stage/stopping" && print -r -- "${installed:t}" > "$stage/switching"
}
put_all_back() {
    undo "$stage"
    stage=''
    restart_if_needed
    if [[ -e $restartMark ]]; then
        finish
        fail "The earlier version is back but its helper does not answer. Check Login Items and $data/logs, then run this again." no_answer
    fi
    undoing=0
    finish
    ended 'Everything is as it was before.'
    if [[ $opened == no ]]; then warn "$menuShut${app:h}."; fi
    total restored
}
# A copy, sync or move that is under way gets a while to finish.
stillBusy='A backup, sync or move is in progress, so the current version stays open. Update when it finishes.'
wait_until_idle() {
    loaded || return 0
    local quietBy=$((SECONDS + idleSeconds)) silent=0 working
    while true; do
        working=0
        at_work "$1" || working=$?
        if (( working == 1 )); then return 0; fi
        if (( working == 0 )); then
            (( SECONDS < quietBy )) || return 1
        else
            # Silence is not a no, so it is asked again. But a helper that never answers must not stay for ever.
            silent=$((silent + 1))
            if (( silent > 2 || silent == 2 && SECONDS >= quietBy )); then return 0; fi
        fi
        sleep 1
    done
}

begin check
wayBack=0           # the earlier app is at hand for a new one that is in place already
installed=''
app=''
trap 'cut_off; total unchanged' EXIT
check_paths
version=$(sw_vers -productVersion)
[[ ${version%%.*} == <26-> && $(uname -m) == arm64 ]] || fail 'Mac Agent Helper needs macOS 26 or later on Apple silicon. Update this Mac first.' old_macos
launchd print "$domain" >/dev/null 2>&1 || fail 'Nobody is signed in on the target Mac. Sign in at the desktop there first.' signed_out
for item in "$data" "$data/logs" "$data/logs/helper."{out,err}.log; do
    [[ ! -L $item ]] || fail 'The data folder or a log is a link. Check it before installing.' in_the_way
done
(( $(print -rn -- "$data/s" | wc -c) <= socketBytes )) || fail "The path of this home folder is too long for the helper. It is $HOME." in_the_way
# A download keeps its mark. The installed copy starts without one, and only when Apple has checked it.
downloaded=0
if is_marked "$sourceApp"; then
    is_released "$sourceApp" || fail 'macOS marked this copy as downloaded, and Apple has not checked it. Get the release from the project page, or build it on this Mac.' signature
    downloaded=1
fi
if (( released )); then is_released "$sourceApp" || fail 'Apple has not checked this copy, so it was not installed. Get the release from the project page.' signature; fi
mkdir -p "$appFolder" "${link:h}" "${plist:h}" "$data/logs"
lock_install
trap stopped EXIT

goingBack=0
if [[ ${sourceApp:A} == "${previous:A}" ]]; then goingBack=1; fi
recover
begin check
# Undoing an unfinished update is already one step back, whichever version is the saved one now.
if (( goingBack && undone )); then
    fail 'The interrupted install was undone. Check the installed version before going back again.'
fi
check_paths
check_helper
check_bundle "$sourceApp"
# From here on these are the very copies that are meant, and nothing that takes their place later.
changing='changed while it was checked. Try again.'
sourceSeal=$(seal "$sourceApp") || fail "$sourceApp $changing" in_the_way
installedSeal=''
wasSeal=''
if [[ -n $installed ]]; then installedSeal=$(seal "$installed") || fail "$installed $changing" in_the_way; fi
if (( downloaded )); then is_released "$sourceApp" || fail "$sourceApp $changing" in_the_way; fi

# An earlier build goes back under its own file name.
target="$(plutil -extract CFBundleName raw "$sourceApp/Contents/Info.plist").app"
(( ${names[(Ie)$target]} )) || fail 'This copy has an unexpected name. Rebuild the bundle before continuing.' signature
toBuild=$(build_of "$sourceApp")
repair=0
if [[ -n $installed ]]; then
    fromBuild=$(build_of "$installed")
    if [[ ${sourceApp:A} == "${installed:A}" ]]; then repair=1; fi
    if (( ! goingBack && ! replaceNewer )) && newer_there "$fromBuild" "$toBuild" "$(commit_of "$installed")" "$(commit_of "$sourceApp")"; then
        [[ $newerBy == commit ]] && fail "The installed app was built from a later commit than this one, so nothing was replaced. Use the newer one, or add --replace-newer." newer
        fail "A newer version is installed, $fromBuild. This one is $toBuild, so nothing was replaced. Use the newer one, or add --replace-newer." newer
    fi
    # Something else put this app here and left the earlier one for us. It becomes the way back, as if we had replaced it ourselves.
    if [[ -n $was ]]; then
        (( repair )) || fail '--was goes with the installed app itself.' other
        check_bundle "$was"
        wasSeal=$(seal "$was") || fail "$was $changing" in_the_way
        fromBuild=$(build_of "$was")
        [[ $fromBuild == <-> && $toBuild == <-> ]] && (( fromBuild < toBuild )) || fail 'The earlier copy is not an earlier version. Nothing was changed.' newer
        check_signer "$was" "$installed"
        wasName="$(plutil -extract CFBundleName raw "$was/Contents/Info.plist").app"
        (( ${names[(Ie)$wasName]} )) || fail 'The earlier copy has an unexpected name.' signature
        wayBack=1
    elif (( repair )) || { [[ ${installed:t} == "$target" ]] && diff -qr "$installed" "$sourceApp" >/dev/null 2>&1; }; then
        if healthy "$installed"; then
            ended 'This version is already installed and answering.'
            if [[ $launch == yes && -z $(open_copies "$installed") ]]; then
                begin open
                open_app
                if [[ $opened == yes ]]; then ended 'Opened Mac Agent Helper.'; else report_failure "$menuShut${app:h}." other; fi
            fi
            trap - EXIT
            finish
            total same
            [[ $opened == yes ]] || exit 5
            exit 0
        fi
    fi
fi
if [[ -n $installed && $repair == 0 ]]; then check_signer "$installed" "$sourceApp"; fi
# Check before the helper creates anything. Someone may already have dragged
# the same build to Applications, without ever running it.
freshHome=0
if [[ -z $was && ( -z $installed || $fromBuild == "$toBuild" ) &&
      ! -e $plist && ! -e $data/config.json && ! -e $data/helper.sqlite ]]; then
    freshHome=1
fi
previousSeal=''
if exists "$previous"; then
    check_bundle "$previous"
    previousSeal=$(seal "$previous") || fail "$previous $changing" in_the_way
fi
check_login_item() {
    [[ -f $plist ]] || return 0
    job_status "$1"
    if [[ $REPLY == held ]]; then fail "$heldBack Then try again." login_items; fi
}
# Nothing in a download is run. Its own copy answers this, further down.
if (( ! downloaded )); then check_login_item "$sourceApp"; fi
size=$(du -sk "$sourceApp" | awk '{print $1}')
for place in "$appFolder" "$data"; do
    free=$(df -k "$place" | awk 'NR == 2 {print $4}')
    [[ $free == <-> ]] && (( free > size * 3 + 51200 )) || fail "Not enough free space for the app. Free about $((size * 3 / 1024 + 50)) MB on the drive with $place." space
done
use_app "$appFolder/$target"
ended 'Checked this copy and this Mac.'

begin copy
copy_app() {
    local copied
    ditto "$1" "$2"
    diff -qr "$1" "$2" >/dev/null 2>&1 || fail 'The app copy differs. Check free space and try again.' space
    copied=$(seal "$2") || fail 'The signature of the copy did not verify. Check free space and try again.' space
    # Whatever came to that place since it was checked is not what was asked for.
    [[ ${copied##* } == ${3##* } && $(seal "$1") == "$3" ]] || fail "$1 changed while it was copied. Look at it, then try again. Nothing was replaced." in_the_way
}
make_folder "$appFolder/.agenthelper-new"
stage=$REPLY
next=$stage/next.app
if [[ -n $was ]]; then
    identity "$installed" > "$stage/next.id"        # it is in place already, and an undo takes it away again
elif (( repair )); then
    print none > "$stage/next.id"       # the app stays where it is
    # Dragged to Applications by hand, it still has the mark on every program in it, and launchd is about to start one of them.
    # macOS may keep others from changing an app. Then it stays as it is, and the start below says so if it is held back.
    if (( downloaded )); then
        xattr -dr com.apple.quarantine "$installed" 2>/dev/null || true
        find "$installed" -type l -exec xattr -d -s com.apple.quarantine {} + 2>/dev/null || true      # -r passes over links, as below
    fi
else
    copy_app "$sourceApp" "$next" "$sourceSeal"
    # macOS holds back any program that carries the mark until somebody answers a question. ditto --noqtn leaves it on.
    if (( downloaded )); then
        xattr -dr com.apple.quarantine "$next" 2>/dev/null || true
        find "$next" -type l -exec xattr -d -s com.apple.quarantine {} + 2>/dev/null || true      # -r passes over links, and Sparkle has some
        ! is_marked "$next" || fail 'The mark of the download could not be left out of the new copy. Try again.' in_the_way
        check_login_item "$next"
    fi
    identity "$next" > "$stage/next.id"
fi
saved=''
if [[ -n $installed ]]; then
    mkdir "$stage/old"
    print -r -- "$installed" > "$stage/was-installed"
    if [[ -n $was ]]; then copy_app "$was" "$stage/old/$wasName" "$wasSeal"; fi
    # Installing the same build again must not push out the copy to go back to.
    difference=1
    if [[ -n $was ]]; then
        if [[ -d $previous ]] && diff -qr "$previous" "$was" >/dev/null 2>&1; then difference=0; fi
    elif (( repair )); then
        difference=0
    elif [[ -d $previous ]]; then
        difference=0
        diff -qr "$installed" "$next" >/dev/null 2>&1 || difference=$?
        (( difference <= 1 )) || fail 'Could not compare versions. Check both copies before updating.'
    fi
    if (( difference == 1 )); then
        make_folder "$data/.saved-copy"
        saved=$REPLY
        print -r -- "$saved" > "$stage/saved"
        copy_app "${was:-$installed}" "$saved/previous.app" "${wasSeal:-$installedSeal}"
        identity "$saved/previous.app" > "$saved/previous.id"
    fi
fi
write_agent "$stage/new.plist" "${next:-$installed}"
ln -s "$cli" "$stage/new.link"
ln -s "$cli" "$stage/new.name"
if exists "$plist"; then
    cp -pP "$plist" "$stage/old.plist"
    same "$plist" "$stage/old.plist" && is_our_job "$stage/old.plist" || fail 'The previous job could not be saved. Check free space.' space
fi
if exists "$link"; then
    cp -pP "$link" "$stage/old.link"
    same "$link" "$stage/old.link" && is_template "$stage/old.link" || fail 'The previous command link could not be saved. Check it first.' in_the_way
fi
if exists "$nameLink"; then
    cp -pP "$nameLink" "$stage/old.name"
    same "$nameLink" "$stage/old.name" && is_template "$stage/old.name" || fail 'The previous command link could not be saved. Check it first.' in_the_way
fi
if [[ -e $restartMark ]] || loaded; then touch "$stage/was-running"; fi
if (( ! repair )); then
    menus=$(open_copies "$installed") || fail "$menuUnknown" busy
    if (( reopen )) || [[ -n $menus ]]; then
        touch "$stage/was-open"
        reopen=1
    fi
fi
print -r -- "$target" > "$stage/ready"
if [[ -n $installed ]]; then wait_until_idle "$installed" || fail "$stillBusy" busy; fi
if (( repair )); then ended 'The app is in place already.'; else ended 'Copied the app and compared it.'; fi

# Keep the old copy on the same volume until the replacement answers.
rollback() {
    trap '' INT TERM HUP
    local why=$problem at=$stageName
    cut_off
    leaving=1
    if [[ $reporting == plain ]]; then warn 'Could not switch to the new copy. Putting everything back.'; fi
    begin undo
    undoing=1
    # This version did not start here. The helper on this Mac reads that, whoever sent the version, and never installs it by itself again.
    if [[ -n $installed && $at == start && $why == (no_answer|other) ]]; then { mkdir -p "$data/updates" && print -r -- "$toBuild" >> "$data/updates/put-back"; } 2>/dev/null || true; fi
    put_all_back
}
trap rollback EXIT
begin stop
mv "$stage/ready" "$stage/switching"
if (( ! repair )); then quit_app "$installed" || fail 'Mac Agent Helper is still open. Quit it, then try again.' busy; fi
touch "$stage/stopping"
stop_agent || fail 'Could not stop the old helper. Check Login Items and try again.' busy
if [[ -n $installed ]]; then ended 'Stopped the earlier version.'; else ended 'Nothing was running.'; fi

begin switch
if (( ! repair )); then
    if [[ -n $installed ]]; then
        mv "$installed" "$stage/old/"
        [[ $(seal "$stage/old/${installed:t}") == "$installedSeal" ]] || fail "$installed changed during the update. Look at it, then try again." in_the_way
    fi
    put "$next" "$app" || fail "Something else arrived at $app. Set it aside, then try again." in_the_way
fi
swap_in "$stage/new.plist" "$plist" "$stage/old.plist" || fail "Something else arrived at $plist. Set it aside, then try again." in_the_way
swap_in "$stage/new.link" "$link" "$stage/old.link" || fail "Something else arrived at $link. Set it aside, then try again." in_the_way
swap_in "$stage/new.name" "$nameLink" "$stage/old.name" || fail "Something else arrived at $nameLink. Set it aside, then try again." in_the_way
ended 'Put the app, its login job and MacAgentHelper in place.'

begin start
held=0
hung=''
if ! within $jobSeconds launchctl bootstrap "$domain" "$plist" || ! wait_for_agent "$app"; then
    job_status "$app"
    if [[ $REPLY != held ]]; then
        loaded || fail 'The helper did not start. Check Login Items and the helper logs.'
        if [[ -n $hung ]]; then
            fail "MacAgentHelper in the app did not answer within $askSeconds seconds, so it was stopped. macOS may be holding it back. Look for a question from macOS on the screen of that Mac, then run this again." no_answer
        fi
        fail "No reply from the helper. Check $data/logs." no_answer
    fi
    # Taking a first install away again would take its switch out of Login Items too, and nobody could allow it.
    if [[ -n $installed && ( $repair == 0 || -n $was ) ]]; then fail "$heldBack Then try again." login_items; fi
    held=1
fi
if [[ -n $saved ]]; then
    if exists "$previous"; then
        [[ -n $previousSeal && $(seal "$previous") == "$previousSeal" ]] || fail "Something else arrived at $previous. Set it aside, then try again." in_the_way
        mv "$previous" "$saved/older.app"
        [[ $(seal "$saved/older.app") == "$previousSeal" ]] || fail "$previous changed during the update. Look at it, then try again." in_the_way
    fi
    put "$saved/previous.app" "$previous" || fail "Could not save the earlier version as $previous. Check that folder." in_the_way
fi
retire "$stage"
rm -f "$restartMark" "$removing"
stage=''
trap - EXIT
result=updated
if [[ -z $installed ]]; then result=installed; firstTime=yes; elif [[ -n $was ]]; then
    result=updated
    if [[ ${was:A} == "${data:A}/updates/was.app" ]]; then rm -rf "$was"; fi         # it is kept as previous.app now
elif (( repair )); then result=repaired; fi
if (( held )); then
    report_failure "$heldBack It starts by itself then." login_items
    result=waiting
else
    ended 'The helper is answering.'
fi

# An empty directory is a one-shot signal, consumed by the installed app.
if (( freshHome )); then mkdir "$data/.first-login-default" || true; fi
installed=$app
begin open
if [[ $launch == yes || $launch == auto && -n $firstTime ]]; then reopen=1; fi
if (( repair )) && [[ -n $(open_copies "$app") ]]; then reopen=0; fi        # it is open already
if (( reopen )); then
    finish
    if [[ $opened == yes ]]; then ended 'Opened Mac Agent Helper.'; else report_failure "$menuShut${app:h}." other; fi
else
    finish
fi
total $result
if (( held )); then exit 4; fi
[[ $opened == yes ]] || exit 5
