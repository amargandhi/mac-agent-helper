#!/bin/zsh
set -euo pipefail

zmodload zsh/datetime zsh/parameter zsh/zselect
# A reader that has gone away must never stop an install half way.
warn() { print -ru2 -- "$1" || true; }
# $1: what did not happen, then what to do about it. $2: one word for the reason, see "Installing" in docs/CONTRACT.md.
fail() {
    if [[ -n $reporting ]]; then broken "$1" "${2:-other}"; fi
    warn "$1"
    # zsh ignores exit in a script that is already on its way out, and would go on with the next step.
    if (( leaving )); then exec /bin/zsh -fc 'exit 1'; fi
    exit 1
}

# --- The stages of an install, for deploy.sh and send.sh. `reporting` is plain or json there, and empty everywhere else.
reporting=''
mac=me              # the Mac these lines are about
stageName=''
stageAt=0
startedAt=$EPOCHREALTIME
before=0            # what another script already spent on this install, in milliseconds
problem=''          # a failed stage has been reported
undoing=0           # putting things back is under way, so a failure now leaves it unfinished
leaving=0           # the clean-up at the end of the script is running
totalled=0
fromBuild=''
toBuild=''
since() { local -i ms=$(( ($EPOCHREALTIME - $1) * 1000 )); REPLY=$ms; }
seconds() { REPLY=$(printf '%.1f s' $(( $1 / 1000.0 ))); }
json() { jq -nc --arg schema agentbar-install/1 --arg mac "$mac" --arg stage "$1" --arg state "$2" --argjson ms "$3" --arg text "${4:-}" --arg error "${5:-}" \
    --arg fix "${6:-}" --arg reason "${7:-}" --arg result "${8:-}" --arg from "$fromBuild" --arg to "$toBuild" \
    '{$schema, $mac, $stage, $state, $ms, $text} + if $error == "" then {} else {$error, $fix, $reason} end
        + if $result == "" then {} else {$result, from: (if $from == "" then null else $from end), $to} end'; }
line() { print -ru $lines -- "$1" 2>/dev/null || true; }
begin() { stageName=$1; stageAt=$EPOCHREALTIME; }
ended() {
    if [[ -z $reporting ]]; then return 0; fi
    since $stageAt
    if [[ $reporting == json ]]; then line "$(json "$stageName" done $REPLY "$1")"; else seconds $REPLY; line "${(l:7:)REPLY}  $1"; fi
}
broken() {
    local text=$1 error fix code=4
    # The first sentence says what did not happen and the rest what to do.
    error=${text%%. *}.; error=${error%..}; error=${error%.}.
    fix=${text#*. }
    if [[ $fix == "$text" ]]; then fix='Run it again.'; fi
    if [[ $2 == (unreachable|no_answer|other) ]]; then code=5; fi
    problem=$2
    since $stageAt
    if [[ $reporting == json ]]; then line "$(json "$stageName" failed $REPLY '' "$error" "$fix" "$2")"; else warn "$text"; fi
    if (( undoing )); then total unfinished; fi
    # zsh ignores exit in a script that is already on its way out, and would go on with the next step.
    if (( leaving )); then exec /bin/zsh -fc "exit $code"; fi
    exit $code
}
total() {
    if [[ -z $reporting ]] || (( totalled )); then return 0; fi
    totalled=1
    local state=done text
    case $1 in
        installed) text='Installed. The helper answers.' ;;
        updated) text='Updated. The helper answers.' ;;
        repaired) text='Repaired. The helper answers.' ;;
        same) text='This version is already installed and answering. Nothing was restarted.' ;;
        waiting) state=failed; text='Installed. The helper starts when it is allowed in Login Items.' ;;
        unchanged) state=failed; text='Nothing was changed.' ;;
        restored) state=failed; text='Everything is as it was before.' ;;
        unfinished) state=failed; text='Not finished. Run it again, and it settles this first.' ;;
    esac
    since $startedAt
    REPLY=$((REPLY + before))
    if [[ $reporting == json ]]; then line "$(json total $state $REPLY "$text" '' '' '' "$1")"; else seconds $REPLY; line "${(l:7:)REPLY}  $text"; fi
}
# Reads the options these two scripts share, after the ones that have a place.
report_options() {
    reporting=plain
    exec {lines}>&1
    trap '' PIPE
    while (( $# )); do
        case $1 in
            --json) reporting=json; shift ;;
            --replace-newer) replaceNewer=1; shift ;;
            --released) released=1; shift ;;
            --was) [[ ${2:-} == /* ]] || { warn 'Give the earlier copy after --was.'; exit 2; }; was=$2; shift 2 ;;
            --after-holds) heedHolds=1; shift ;;
            --id) [[ ${2:-} =~ $macID ]] || { warn "Provide that Mac's hardware ID after --id."; exit 2; }; wantedID=$2; shift 2 ;;
            --mac) [[ ${2:-} =~ $sshName ]] || { warn 'Give one name after --mac.'; exit 2; }; mac=$2; shift 2 ;;
            --also) [[ ${2:-} =~ $sshName ]] || { warn 'Give one SSH name after --also.'; exit 2; }; also+=("$2"); shift 2 ;;
            --before) [[ ${2:-} == <0-> ]] || { warn 'Give milliseconds after --before.'; exit 2; }; before=$2; shift 2 ;;
            *) warn "Unknown option $1."; exit 2 ;;
        esac
    done
}
sshName='^[a-zA-Z0-9_][a-zA-Z0-9_.@-]*$'
replaceNewer=0
macID='^[A-Za-z0-9-]{8,64}$'
heedHolds=0         # wait for the holds of agents as well, for updates that no person started at this Mac
wantedID=''         # the hardware ID that the other Mac has to have, for send.sh
released=0          # only a copy that Apple has checked, for updates that no person picked by hand
was=''              # the app that was in this place until something else replaced it, for deploy.sh
also=()             # other SSH names of the same Mac, for send.sh

exists() { [[ -e $1 || -L $1 ]]; }

label=com.agenthelper.helper
domain=gui/$UID
data="$HOME/Library/Application Support/AgentHelper"
plist=$HOME/Library/LaunchAgents/$label.plist
# The command has two names, and both links lead to the same program. nameLink is what people and agents type. link is its first name, which goes on working.
# The work folders below keep them as *.link and *.name. An installer from before the second name knows only the first, and leaves the other one alone.
nameLink=$HOME/.local/bin/MacAgentHelper
link=$HOME/.local/bin/agentbar
previous="$data/previous.app"
record=$data/.install.folders      # the folders an install made for itself, see make_folder
restartMark=$data/.restart-needed  # an install put the earlier helper back, but it has not answered yet
systemApps=/Applications
userApps=$HOME/Applications
# The current file name, then the one used before the app was renamed.
names=('Mac Agent Helper.app' 'Agent Helper.app')
name=$names[1]
reopen=0
undone=0                           # this run settled an update that had not finished
removing=$data/.removing           # a removal passed its checks and stopped the helper. Not a yes for the next run
replySeconds=30
askSeconds=30       # how long one of our own programs may take to answer, see `within`
stopSeconds=20
idleSeconds=20      # how long to wait for a copy or backup that is under way
toolSeconds=20      # how long macOS's own tools may take to answer about our job
jobSeconds=60       # and to start or stop it: a helper has 20 seconds to stop in the ordinary way
lookSeconds=60      # how long another Mac may take over the first look at it
sendSeconds=1200    # and over a whole install. Far more than it needs, so one that never comes back does not hold us up for ever
socketBytes=103     # macOS takes no longer path for a socket

# Runs a program for at most $1 seconds, then stops that one process, nothing else, and returns 124.
# macOS can hold a program back before its first line, so ours are never trusted to end by themselves.
within() {
    local pid rc=0
    local -F by=$((EPOCHREALTIME + $1))
    shift
    "$@" </dev/null &
    pid=$!
    # Our own list of jobs, not the number alone: a number can be given to somebody else's program once ours has ended.
    while [[ " ${(j: :)${(v)jobstates}}" == *":$pid=running"* ]]; do
        if (( EPOCHREALTIME >= by )); then
            kill -KILL $pid 2>/dev/null || true
            wait $pid 2>/dev/null || true
            return 124
        fi
        zselect -t 5 || true
    done
    wait $pid || rc=$?
    return $rc
}
# What the program at $1 says is in REPLY. hung is that program if it had to be stopped the last time one was asked.
hung=''
ask() {
    local rc=0
    hung=''
    REPLY=$(within $askSeconds "$@" 2>/dev/null) || rc=$?
    if (( rc == 124 )); then hung=$1; fi
    return $rc
}

# launchctl and lsof ask other parts of macOS, and can wait for them without end.
launchd() { within $toolSeconds launchctl "$@"; }

use_app() {
    app=$1
    cli=$app/Contents/MacOS/agentbar
    helper=$app/Contents/MacOS/agent-helperd
}

# Follow an existing installation, under either name, even if directory permissions have changed.
select_app() {
    local item
    local -a found unfinished
    for item in "$systemApps/"$^names "$userApps/"$^names; do
        if exists "$item"; then found+=("$item"); fi
    done
    (( $#found < 2 )) ||
        fail "Found two copies of Mac Agent Helper, $found[1] and $found[2]. Set one aside before continuing." in_the_way
    installed=${found[1]:-}
    unfinished=("$systemApps"/.agenthelper-new.*/switching(N.U) "$userApps"/.agenthelper-new.*/switching(N.U))
    if [[ -n $installed ]]; then
        appFolder=${installed:h}
    elif (( $#unfinished )); then
        appFolder=${unfinished[1]:h:h}
    elif [[ -w $systemApps ]]; then
        appFolder=$systemApps
    else
        appFolder=$userApps
    fi
    use_app "${installed:-$appFolder/$name}"
}

# The same entry keeps this through a rename. A copy, or another entry under the same name, never has it.
identity() { [[ -n ${1:-} ]] && exists "$1" && stat -f '%i:%B' "$1"; }

# Where a link leads, to the last character, in REPLY. $(…) alone drops line ends.
read_link() { REPLY=$(readlink -n "$1" && print -rn -- .) && REPLY=${REPLY%.}; }

# Is the entry at $1 what the saved copy at $2 holds?
same() {
    local kept
    if [[ -L $2 ]]; then
        [[ -L $1 ]] && read_link "$2" && kept=$REPLY && read_link "$1" && [[ $REPLY == "$kept" ]]
    else
        [[ -f $1 && ! -L $1 ]] && cmp -s "$1" "$2"
    fi
}

# Moves $1 to the name $2. Whatever has that name already, or takes it meanwhile, is left alone.
put() {
    local id inside=$2/${1:t} to
    if exists "$2"; then return 1; fi
    id=$(identity "$1") || return 1
    if [[ -L $1 ]]; then
        read_link "$1"; to=$REPLY; inside=$2/${to:t}
        ln -sh "$to" "$2" 2>/dev/null || return 1
        if same "$2" "$1"; then rm "$1"; return 0; fi
        # A folder arrived under that name, and the link went inside it.
        if same "$inside" "$1"; then rm "$inside"; fi
    elif [[ -f $1 ]]; then
        link "$1" "$2" 2>/dev/null || return 1
        rm "$1"
        return 0
    else
        mv -n "$1" "$2" || return 1
        if [[ $(identity "$2") == "$id" ]]; then return 0; fi
        if [[ $(identity "$inside") == "$id" ]]; then mv "$inside" "$1"; fi
    fi
    return 1
}

# Folders made here are written down with their identity. Only those are ever cleared, whatever a folder is called.
# The record only grows during a run: "new PATH" before a folder is made, "ID PATH" after, "kept ID PATH" when it is given up.
make_folder() {
    REPLY=$(mktemp -u "$1.XXXXXXXX") && print -r -- "new $REPLY" >> "$record" && mkdir -m 700 "$REPLY" &&
        print -r -- "$(identity "$REPLY") $REPLY" >> "$record" ||
        fail "Could not make a folder in ${1:h}. Check free space and permissions."
}
ours() {
    local id line
    local -a from
    [[ -d $1 && ! -L $1 && -f $record ]] || return 1
    id=$(identity "$1") || return 1
    # A finished switch or removal was renamed, and is written down under its first name.
    from=("$id $1")
    if [[ ${1:t} == .agenthelper-done.* ]]; then from+=("$id ${1:h}/.agenthelper-"{new,out}".${1:e}"); fi
    local -i found=0
    while read -r line; do
        if (( ${from[(Ie)$line]} )); then found=1; fi
        if [[ $line == "kept $id "* ]]; then return 1; fi
    done < "$record"
    (( found ))
}
# An empty folder made just as a run was cut off: its path was written down and its identity was not.
half_made() { [[ -d $1 && ! -L $1 && -f $record ]] && grep -qxF -- "new $1" "$record"; }
# Keep this folder for good: it holds something that is not ours.
forget() { print -r -- "kept $(identity "$1") $1" >> "$record"; }
# A file under that name that we did not write says nothing about any folder, and must not be cleared either.
check_record() {
    if ! exists "$record"; then return 0; fi
    [[ -f $record && ! -L $record ]] && ! grep -qvE '^(new|(kept )?[0-9]+:[0-9]+) /' "$record" ||
        fail "Something else is using $record. Set it aside, then try again." in_the_way
}

# Makes $2 what $1 holds, or takes it away if $1 is empty. $3 holds what is expected there now; anything else is left alone.
swap_in() {
    local new=$1 place=$2 old=$3 desk
    if [[ -n $new ]] && same "$place" "$new"; then return 0; fi
    if exists "$place"; then
        same "$place" "$old" || return 1
    elif [[ -z $new ]]; then
        return 0
    fi
    # Both names of the command are in one folder, so the desk of the second one says so. See recover.
    if [[ $place == "$nameLink" ]]; then make_folder "${place:h}/.agenthelper.name"; else make_folder "${place:h}/.agenthelper"; fi
    desk=$REPLY
    if [[ -n $new ]]; then
        cp -pP "$new" "$desk/new"
        same "$desk/new" "$new" || fail "Could not copy ${place:t}. Check free space."
    fi
    if exists "$place"; then mv "$place" "$desk/old" && exists "$desk/old" || return 1; fi
    if exists "$desk/old" && ! same "$desk/old" "$old"; then
        put_back "$desk" "$place"
        return 1
    fi
    if [[ -n $new ]]; then put "$desk/new" "$place" || return 1; fi
    rm -rf "$desk"
    if [[ -z $new ]] && exists "$place"; then return 1; fi
}
# Clears a folder of swap_in. Something that arrived just as it was being replaced goes back, or stays where it is and is named.
settle() { if exists "$1/old" && ! is_template "$1/old"; then put_back "$1" "$2"; else rm -rf "$1"; fi; }
put_back() {
    if put "$1/old" "$2"; then rm -rf "$1"; return 0; fi
    forget "$1"
    warn "Something else was using ${2:t}. It is safe at $1/old."
}

# True for a command inside our app in the chosen folder, under either name.
is_ours() {
    local item
    for item in $names; do
        if [[ $1 == "$appFolder/$item/Contents/MacOS/$2" ]]; then return 0; fi
    done
    return 1
}

# True if macOS marked anything in the app at $1 as downloaded. The mark on one program is enough to hold it back.
is_marked() { [[ $(xattr -r "$1" 2>/dev/null) == *': com.apple.quarantine'* ]]; }

is_bundle() {
    [[ -d $1 && ! -L $1 && -x $1/Contents/MacOS/agentbar &&
        -x $1/Contents/MacOS/agent-helperd && -x $1/Contents/MacOS/AgentHelperApp &&
        $(plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist") == com.agenthelper.app ]]
}
is_signed() {
    codesign --verify --deep --strict -R='identifier "com.agenthelper.app"' "$1" &&
        codesign --verify --strict -R='identifier "com.agenthelper.helper"' "$1/Contents/MacOS/agent-helperd" &&
        codesign --verify --strict -R='identifier "com.agenthelper.agentbar"' "$1/Contents/MacOS/agentbar"
}
check_bundle() {
    is_bundle "$1" || fail 'This copy is not a Mac Agent Helper bundle. Set it aside and try again.' signature
    is_signed "$1" || fail 'The app signature did not verify. Rebuild the bundle before continuing.' signature
}
# Signed with a Developer ID and checked by Apple, which is what a downloaded copy has to be.
is_released() { codesign --verify --deep --strict -R='anchor apple generic and notarized' "$1" >/dev/null 2>&1; }
# The team that signed the app at $1. Nothing for a copy signed without a certificate.
team_of() { codesign -d --verbose=2 "$1" 2>&1 | awk -F= '$1 == "TeamIdentifier" && $2 ~ /^[A-Z0-9]+$/ && !n++ {print $2}'; }
# Every program in the app at $1 is signed by team $2, and Apple vouches for the certificate. Which kind it is does not matter,
# so a development build can be followed by a release with a Developer ID, and the other way round.
is_from_team() {
    local part
    for part in "$1" "$1"/Contents/MacOS/{agent-helperd,agentbar} "$1"/Contents/MacOS/MacAgentHelper(N); do
        codesign --verify --strict -R="anchor apple generic and certificate leaf[subject.OU] = \"$2\"" "$part" >/dev/null 2>&1 || return 1
    done
}
# May the app at $2 take the place of the one at $1? The installed app decides, because whoever signed it is who the owner chose.
anySigner=0         # only the tests set this, in their own copy of this file. No option or variable reaches it
check_signer() {
    local team
    if (( anySigner )); then return 0; fi
    team=$(team_of "$1") || team=''
    [[ -n $team ]] || fail 'The installed copy is not signed by a team, so nothing can show that this one comes from the same people. Remove the installed one first, then install this one. Your settings, chats and saved chats stay.' signature
    is_from_team "$2" "$team" || fail 'This copy is not signed by the people who signed the installed one. Get it from where you got the installed one. If you do trust this copy, remove the installed one first: your settings, chats and saved chats stay.' signature
}
# The same without stopping, and without a word.
verified() { { is_bundle "$1" && is_signed "$1"; } >/dev/null 2>&1; }
# This very app: its place on the drive, and a sum over everything its signature covers. Fails if the signature does not hold.
seal() {
    local sum
    verified "$1" || return 1
    sum=$(codesign -d --verbose=4 "$1" 2>&1 | awk -F= '$1 == "CDHash" && !n++ {print $2}')
    [[ -n $sum ]] && print -r -- "$(identity "$1") $sum"
}

# The login job exactly as we write it, for our app in the chosen folder. An owner's change to it must not be lost.
is_our_job() {
    local item mine theirs
    [[ -f $1 && ! -L $1 ]] || return 1
    theirs=$(plutil -convert json -o - -- "$1" 2>/dev/null | jq -Sc . 2>/dev/null) || return 1
    for item in $names; do
        mine=$(job_json "$appFolder/$item/Contents/MacOS/agent-helperd")
        if [[ $theirs == "$mine" || $theirs == "$(print -r -- "$mine" | jq -Sc 'del(.ExitTimeOut)')" ]]; then return 0; fi
    done
    return 1
}
job_json() {
    jq -nSc --arg label "$label" --arg helper "$1" --arg logs "$data/logs" '{Label: $label, ProgramArguments: [$helper],
        AssociatedBundleIdentifiers: ["com.agenthelper.app"], ProcessType: "Interactive", KeepAlive: true, RunAtLoad: true, ExitTimeOut: 20,
        StandardOutPath: ($logs + "/helper.out.log"), StandardErrorPath: ($logs + "/helper.err.log")}'
}
is_template() { if [[ -L $1 ]]; then read_link "$1" && { is_ours "$REPLY" agentbar || is_ours "$REPLY" MacAgentHelper; }; else is_our_job "$1"; fi; }

check_paths() {
    [[ $UID != 0 && $HOME == /* && $HOME != / ]] || fail 'Run this as the signed-in Mac user.'
    [[ -z ${AGENTHELPER_HOME+x} ]] || fail 'Unset AGENTHELPER_HOME before managing the installed helper.'
    select_app
    if [[ -n $installed ]]; then check_bundle "$installed"; fi
    local name_of
    for name_of in "$nameLink" "$link"; do
        if exists "$name_of"; then
            [[ -L $name_of ]] && is_template "$name_of" ||
                fail "Another command uses ~/.local/bin/${name_of:t}. Set it aside first." in_the_way
        fi
    done
    if exists "$plist"; then
        is_our_job "$plist" || fail "The login job has changed. Set it aside before continuing. It is $plist." in_the_way
    fi
}

build_of() { plutil -extract CFBundleVersion raw "$1/Contents/Info.plist"; }
# The commit the app at $1 was built from and the commit's time, as "COMMIT TIME". Nothing for a build from before tools/bundle.sh wrote them (1.0.0).
commit_of() {
    local c t
    c=$(plutil -extract AgentHelperCommit raw "$1/Contents/Info.plist" 2>/dev/null) &&
        t=$(plutil -extract AgentHelperCommitTime raw "$1/Contents/Info.plist" 2>/dev/null) && print -r -- "$c $t"
    return 0
}
# Is the build that is there newer than the one that came? $1 and $2 are their build numbers, $3 and $4 their commits as commit_of gives them.
# Between two different commits their times decide, so an older commit built later, or on a Mac with a wrong clock, never counts as newer.
# A build from changes not yet committed has its commit with -dirty, and counts as that commit. Without both commits the build numbers decide, as before.
# newerBy says which decided, commit or build, so the refusal can say why.
newer_there() {
    local -a from=(${=3}) to=(${=4}); newerBy=build
    if (( $#from == 2 && $#to == 2 )) && [[ $from[1] =~ '^[0-9a-f]{40}(-dirty)?$' && $to[1] =~ '^[0-9a-f]{40}(-dirty)?$' &&
          ${from[1]%-dirty} != "${to[1]%-dirty}" && $from[2] == <-> && $to[2] == <-> && $from[2] != "$to[2]" ]]; then
        newerBy=commit; (( from[2] > to[2] ))
        return
    fi
    [[ $1 == <-> && $2 == <-> ]] && (( $1 > $2 ))
}

# What macOS says about our login job: on, held (switched off in Login Items), off or unknown. Asked by the command in the app at $1.
job_status() {
    # One that was just stopped is not asked again.
    [[ $hung != "$1/Contents/MacOS/agentbar" ]] && ask "$1/Contents/MacOS/agentbar" install --login-item && [[ $REPLY == (on|held|off) ]] || REPLY=unknown
}
heldBack='macOS is not letting the helper start. Allow Mac Agent Helper in System Settings, General, Login Items & Extensions.'

# Both names of the command lead to the program in the app that is used now.
linked() {
    local place
    for place in "$nameLink" "$link"; do [[ -L $place ]] && read_link "$place" && [[ $REPLY == "$cli" ]] || return 1; done
}
# The app, its job and its links are exactly what we would put there, and the helper in it answers.
healthy() {
    use_app "$1"
    [[ ! -e $restartMark && -f $plist && ! -L $plist && $(plutil -convert json -o - -- "$plist" 2>/dev/null | jq -Sc .) == "$(job_json "$helper")" ]] &&
        linked && job_answers && right_build "$1"
}
# Is the helper that answers of the same build as the app at $1? When something else replaced the app, the earlier helper goes on running.
# An app from before its helper said this cannot be asked.
right_build() {
    grep -qs '^right_build()' "$1/Contents/Resources/install/service.sh" || return 0
    [[ $(print -r -- "$answered" | jq -r '.data.update.build // ""' 2>/dev/null) == "$(build_of "$1")" ]]
}

# A helper that is copying, backing up or moving files is left to finish. It says so itself. 1 is its clear no, 2 is no answer from it.
at_work() {
    ask "$1/Contents/MacOS/agentbar" --json snapshot me || return 2
    REPLY=$(print -r -- "$REPLY" | jq -r -s --argjson holds "$heedHolds" 'if length == 1 and .[0].outcome == "complete" then (.[0].data |
        any(.update.busy[]?; $holds == 1 or .reason != "hold") or .sync.running == true or .backup.running == true or any(.storage.stores[]?; .phase == "copying" or .phase == "verifying")) else "silent" end' 2>/dev/null) || return 2
    case $REPLY in true) return 0 ;; false) return 1 ;; *) return 2 ;; esac
}

# $2: the app it is for, when that is not in its place yet. An app from before the longer stop would not know such a job as its own and could not be updated or removed.
write_agent() {
    local own=${2:-${helper:h:h:h}}/Contents/Resources/install/service.sh
    if [[ -f $own ]] && ! grep -q ExitTimeOut "$own"; then job_json "$helper" | jq -Sc 'del(.ExitTimeOut)' > "$1"; else job_json "$helper" > "$1"; fi
    plutil -convert xml1 "$1"
    plutil -lint -s "$1"
    is_our_job "$1" || fail 'Could not write the login job. Check free space.'
    chmod 600 "$1"
}

# True if macOS has our job, false if it certainly has not. 113 is launchctl's answer for a job it does not know.
loaded() {
    local rc=0
    launchd print "$domain/$label" >/dev/null 2>&1 || rc=$?
    if (( rc == 0 )); then return 0; fi
    if (( rc == 113 )) && launchd print "$domain" >/dev/null 2>&1; then return 1; fi
    fail "macOS did not say whether the helper is running (launchctl $rc). Sign in at the desktop on this Mac, then try again." signed_out
}

# A helper holds this lock for as long as it runs, whoever started it.
helper_runs() {
    [[ -f $data/helper.lock ]] || return 1
    local rc=0
    lockf -k -s -t "${1:-0}" "$data/helper.lock" true 2>/dev/null || rc=$?
    if (( rc == 0 )); then return 1; fi
    (( rc == 75 )) || fail "Could not check $data/helper.lock. Look at that file, then try again."
}

# The process number macOS gives for our job. Nothing while the job has no process.
job_pid() {
    launchd print "$domain/$label" 2>/dev/null | awk '$1 == "pid" && $2 == "=" && !n++ {print $3}' | grep -E '^[1-9][0-9]*$'
}
# The same, only when that process runs from the app that is installed now.
job_runs() {
    REPLY=$(job_pid) && [[ $(ps -ww -o comm= -p "$REPLY" 2>/dev/null) == "$helper" ]]
}

# The job and the helper have to belong together before anything is changed.
check_helper() {
    if loaded; then
        exists "$plist" || fail "The helper is running without its login job file. Stop it with: launchctl bootout $domain/$label"
        # A job that is just starting has a process in a moment. One that never gets the lock is blocked by another helper.
        for attempt in {1..5}; do
            if [[ -n $(job_pid) ]] || ! helper_runs; then return 0; fi
            sleep 0.5
        done
    elif ! helper_runs; then
        return 0
    fi
    fail 'A helper that was started by hand is running. Quit it first, then try again.' busy
}

stop_agent() {
    if loaded; then
        # One that never came back may have done its work all the same, so what macOS says next counts.
        within $jobSeconds launchctl bootout "$domain/$label" || (( $? == 124 )) || return 1
        for attempt in {1..50}; do
            if ! loaded; then break; fi
            sleep 0.1
        done
        if loaded; then return 1; fi
    fi
    if helper_runs $stopSeconds; then return 1; fi
}

# A complete answer comes from a running helper. With none, agentbar answers from its recording and says it is partial.
# One that has only just started answers too, before it has read anything. Its state is unknown then, and that proves nothing yet.
answered=''
helper_answers() {
    ask "$cli" --json snapshot me || return 1
    answered=$REPLY
    print -r -- "$REPLY" | jq -e -s 'length == 1 and (.[0] |
        .schema == "agentbar/1" and .outcome == "complete" and .error == null and (.data.id | type == "string") and .data.state != "unknown")' >/dev/null 2>&1
}
is_live() { print -r -- "$answered" | jq -e -s '.[0].data.state == "live"' >/dev/null 2>&1; }
# The process $1 is the one that listens on the helper's socket, so any answer came from it.
serves() { within $toolSeconds lsof -a -p "$1" -U -Fn 2>/dev/null | grep '^n.*/AgentHelper/s$' >/dev/null; }
job_answers() { local pid; job_runs && pid=$REPLY && helper_answers && job_runs && [[ $REPLY == "$pid" ]] && serves "$pid"; }
# $1: the app it has to be. Without it any build of ours will do. It is waited for until its readings are live. When the time is up and a part of them
# is still missing, because a drive on this Mac does not answer, a helper that has read the others is good enough: that is not the fault of this version.
wait_for_agent() {
    local deadline=$((SECONDS + replySeconds)) reads=1
    while (( SECONDS < deadline )); do
        reads=1
        if job_answers && { [[ -z ${1:-} ]] || right_build "$1"; }; then
            if is_live; then return 0; fi
            reads=0
        fi
        sleep 0.5
    done
    return $reads
}

# Starts the helper that is installed now and forgets the reminder once it answers.
start_again() {
    [[ -f $plist ]] || return 1
    loaded || within $jobSeconds launchctl bootstrap "$domain" "$plist" || return 1
    wait_for_agent || return 1
    rm -f "$restartMark"
}

# The menu app, only when it runs from the given copy and carries our identity.
# A copy left open through an earlier update has lost its file, so its signature cannot be read. macOS still knows its identifier.
runs_our_app() {
    codesign --verify -R='identifier "com.agenthelper.app"' "$1" 2>/dev/null ||
        [[ $(lsappinfo info -only bundleid "$1" 2>/dev/null) == *'="com.agenthelper.app"' ]]
}

# Lists the menu apps running from the copy at $1. Fails if that cannot be told for certain.
open_copies() {
    local pid ids where at app rc=0
    [[ -n ${1:-} ]] || return 0
    # One folder can be reached by two paths, as /tmp and /private/tmp. The last name stays as it is: an old name that leads to the new app is another copy.
    app=${1:h:A}/${1:t}
    ids=$(pgrep -x -U "$UID" AgentHelperApp) || rc=$?
    if (( rc == 1 )); then return 0; fi
    (( rc == 0 )) || return 1
    for pid in ${(f)ids}; do
        where=$(ps -ww -o comm= -p "$pid") || where=''
        at=${where%/Contents/MacOS/AgentHelperApp}
        if [[ -n $where && ( $at == "$where" || ${at:h:A}/${at:t} != "$app" ) ]]; then continue; fi
        if [[ -n $where ]] && runs_our_app "$pid"; then
            print "$pid"
        elif kill -0 "$pid" 2>/dev/null; then
            return 1
        fi
    done
}
menuUnknown='Could not tell whether the menu bar app is open. Quit Mac Agent Helper, then try again.'

quit_app() {
    local found
    found=$(open_copies "$1") || fail "$menuUnknown"
    if [[ -z $found ]]; then return 0; fi
    kill -TERM ${(f)found} 2>/dev/null || true
    for attempt in {1..50}; do
        found=$(open_copies "$1") || fail "$menuUnknown"
        if [[ -z $found ]]; then return 0; fi
        sleep 0.1
    done
    return 1
}

# One install or removal at a time. The lock goes when this script ends, however it ends.
lock_install() {
    local file=$data/.install.lock
    [[ ! -L $data && ! -L $file ]] || fail 'The data folder or its lock is a link. Check it before continuing.'
    zmodload zsh/system
    : >> "$file"
    zsystem flock -t 0 -f lockFile "$file" || fail 'Another install or removal is running. Wait for it to finish.' busy
    check_record
}

# A switch leaves its work folder beside the app until the new copy answers:
#   switching  the new copy's file name, written last, just before anything moves
#   stopping   the menu is closed, and from here on the helper may have stopped and files may have moved
#   next.app, next.id, old/, old.plist, new.plist, old.link, new.link, old.name, new.name, saved, was-installed, was-running, was-open
# Renaming the folder to .agenthelper-done ends the switch in one step.
retire() { mv "$1" "$appFolder/.agenthelper-done.${1:e}"; }

# Did this switch put the app at $2 there? Installs before this record existed can only go by its identifier.
came_from() {
    if [[ -f $1/next.id ]]; then [[ $(identity "$2") == "$(<"$1/next.id")" ]]; return; fi
    has_our_name "$2"
}
has_our_name() { [[ ! -L $1 && $(plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null) == com.agenthelper.app ]]; }

# Put back what an unfinished switch replaced. Safe to run again if it is interrupted too.
undo() {
    local work=$1 back='' saved='' blocked='' oldJob='' oldLink='' oldName='' target=$appFolder/$(<"$1/switching")
    local -a old
    (( ${names[(Ie)${target:t}]} )) || fail "Unexpected files in $work. Check them before continuing."
    if [[ -e $work/was-open ]]; then reopen=1; fi
    if [[ -f $work/next.id && ! -e $work/stopping ]]; then
        retire "$work"      # nothing but the menu was touched
        return 0
    fi
    if ! exists "$work/next.app" && exists "$target" && came_from "$work" "$target"; then
        if [[ -n $(open_copies "$target") ]]; then touch "$work/was-open"; reopen=1; fi
        quit_app "$target" || fail "Mac Agent Helper is still open. Quit it, then run this again. The files are in $work."
        stop_agent || fail "Could not stop the helper. Check Login Items, then run this again. The files are in $work."
        put "$target" "$work/next.app" || fail "Could not set the new copy aside. The files are in $work."
    else
        stop_agent || fail "Could not stop the helper. Check Login Items, then run this again. The files are in $work."
    fi
    old=("$work"/old/*.app(N))
    if (( $#old )); then
        back=$appFolder/${old[1]:t}
        put "$old[1]" "$back" || fail "Found $back and an earlier copy in $work. Set one aside before continuing."
    elif [[ -f $work/was-installed ]]; then
        back=$(<"$work/was-installed")
    elif [[ -d $work/old ]]; then
        old=("$appFolder/"$^names(N/))
        back=${old[1]:-}
    fi
    installed=$back
    use_app "$target"
    if [[ ! -f $work/new.plist ]]; then write_agent "$work/new.plist"; fi
    if [[ ! -L $work/new.link ]]; then ln -s "$cli" "$work/new.link"; fi
    use_app "${back:-$target}"
    if [[ -f $work/old.plist ]]; then oldJob=$work/old.plist; fi
    if [[ -L $work/old.link ]]; then oldLink=$work/old.link; fi
    # With nothing to put back, somebody else's entry may stay. Ours may not.
    if ! swap_in "$oldJob" "$plist" "$work/new.plist" && { [[ -n $oldJob ]] || same "$plist" "$work/new.plist"; }; then blocked=$plist; fi
    if ! swap_in "$oldLink" "$link" "$work/new.link" && { [[ -n $oldLink ]] || same "$link" "$work/new.link"; }; then blocked=$link; fi
    # Without new.name this switch never came to the second name.
    if [[ -L $work/new.name ]]; then
        if [[ -L $work/old.name ]]; then oldName=$work/old.name; fi
        if ! swap_in "$oldName" "$nameLink" "$work/new.name" && { [[ -n $oldName ]] || same "$nameLink" "$work/new.name"; }; then blocked=$nameLink; fi
    fi
    if [[ -f $work/saved ]]; then saved=$(<"$work/saved"); fi
    if [[ -n $saved ]] && ours "$saved"; then
        # Only the copy this switch put there makes way. Anything else came from somebody.
        if exists "$previous" && published "$saved"; then mv "$previous" "$saved/unused.app"; fi
        if exists "$saved/older.app" && ! put "$saved/older.app" "$previous"; then blocked=$previous; fi
    fi
    [[ -z $blocked ]] || fail "Something else is using $blocked. Set it aside, then run this again. The earlier files are in $work${saved:+ and $saved}." in_the_way
    if [[ -e $work/was-running ]]; then touch "$restartMark"; fi
    retire "$work"
}

published() {
    if [[ -f $1/previous.id ]]; then [[ $(identity "$previous") == "$(<"$1/previous.id")" ]]; else [[ -d $1/older.app ]] && verified "$previous"; fi
}

# The reminder outlives a failed start, so the next run tries again and an update that works settles it.
restart_if_needed() {
    if [[ ! -e $restartMark ]]; then return 0; fi
    if start_again; then undone=1; return 0; fi
    warn "The previous helper is back but does not answer. Check Login Items and $data/logs, then run this again."
}

# An update that an installer from before the record left half way. It has to be whole and all of it ours.
# Anything else with such a name is left alone, and if it says it is an unfinished switch nothing goes on until somebody has looked.
adopt() {
    local work item found new
    local -a inside old copies
    local known='(switching|next.app|old|old.plist|new.plist|restore.plist|old.link|link|was-running|was-open)'
    for work in "$appFolder"/.agenthelper-new.*(N/U); do
        if ours "$work" || ! exists "$work/switching"; then continue; fi
        inside=("$work"/*(DN:t))
        old=("$work"/old/*(DN))
        new=$work/next.app
        if ! exists "$new"; then new=$appFolder/$(head -1 "$work/switching" 2>/dev/null); fi
        [[ -f $work/switching && ! -L $work/switching && ${names[(Ie)$(<"$work/switching")]} != 0 ]] &&
            (( ! ${#inside:#${~known}} && $#old < 2 )) && { (( ! $#old )) || verified "$old[1]"; } && verified "$new" ||
            fail "Found what looks like an unfinished install at $work, but could not confirm it. Look at it and set it aside, then try again." in_the_way
        # The copy it saved was made after the work folder and before the switch began.
        copies=()
        for found in "$data"/.saved-copy.????????(N/U); do
            inside=("$found"/*(DN))
            if ours "$found" || (( ! $#inside || ${#inside:#*/((previous|older|unused).app|previous.id)} )); then continue; fi
            for item in ${(M)inside:#*.app}; do verified "$item" || continue 2; done
            if (( $(stat -f %B "$found") >= $(stat -f %B "$work") && $(stat -f %B "$found") <= $(stat -f %m "$work/switching") )); then
                copies+=("$found")
            fi
        done
        (( $#copies < 2 )) || fail "Could not tell which saved copy the interrupted install made. Check $copies[1] and $copies[2]." in_the_way
        print -r -- "$(identity "$work") $work" >> "$record"
        if (( $#copies )); then
            print -r -- "$(identity "$copies[1]") $copies[1]" >> "$record"
            if [[ -d $copies[1]/older.app ]]; then print -r -- "$copies[1]" > "$work/saved"; fi
        fi
    done
}

# A removal keeps what it takes away in .agenthelper-out until that is known to be what was checked. $1 holds
#   was, app.id    where the app was and its identity
#   old.plist, old.link, old.name    the job and the links as they were. Missing means there was none
#   removed.app    the app, once it has left its place
# Finishes a removal that was cut off after that, or puts back an app that only took the place of ours.
settle_removal() {
    local was
    if ! exists "$1/removed.app"; then rm -rf "$1"; return 0; fi
    if [[ -f $1/app.id && $(identity "$1/removed.app") == "$(<"$1/app.id")" ]] && verified "$1/removed.app"; then retire "$1"; return 0; fi
    was=$(<"$1/was")
    if put "$1/removed.app" "$was"; then rm -rf "$1"; return 0; fi
    forget "$1"
    fail "Another app took the place of Mac Agent Helper while it was being removed. It is safe at $1/removed.app, and $was is something else again. Set one aside, then try again."
}

# Settings on their way to the Trash. `MacAgentHelper uninstall --settings` writes the name of the folder it gathers them in here before it moves the first one.
# If it was cut off they all go back: half of them would be worse than all. A folder that is gone already is in the Trash, whole.
settingsMark=$data/.settings-leaving
settle_settings() {
    local folder item inner
    [[ -f $settingsMark && ! -L $settingsMark ]] || return 0
    folder=$(<"$settingsMark")
    if [[ $folder =~ '^Mac Agent Helper settings [0-9A-F]{8}$' && -d $data/$folder && ! -L $data/$folder ]]; then
        folder=$data/$folder
        for item in "$folder"/*(DN); do
            if put "$item" "$data/${item:t}"; then continue; fi
            # Only what is ours was taken out of a folder with other things in it.
            if [[ -d $item && ! -L $item && ${item:t} != *.app ]]; then
                for inner in "$item"/*(DN); do put "$inner" "$data/${item:t}/${inner:t}" || true; done
                rmdir "$item" 2>/dev/null || true
            fi
        done
        rmdir "$folder" 2>/dev/null || warn "Something else was already where these settings belong. They are safe at $folder."
    fi
    rm -f "$settingsMark"
}

# Settle anything an interrupted run left behind.
recover() {
    local work
    begin undo
    settle_settings
    adopt
    for work in {"$systemApps","$userApps"}/.agenthelper-out.*(N/U); do if ours "$work"; then settle_removal "$work"; fi; done
    for work in "${plist:h}"/.agenthelper.*(N/U); do if ours "$work"; then settle "$work" "$plist"; fi; done
    for work in "${link:h}"/.agenthelper.*(N/U); do
        if ! ours "$work"; then continue; fi
        if [[ ${work:t} == .agenthelper.name.* ]]; then settle "$work" "$nameLink"; else settle "$work" "$link"; fi
    done
    for work in "$appFolder"/.agenthelper-new.*(N/U); do
        if ! ours "$work"; then continue; fi
        if [[ -f $work/switching ]]; then
            if [[ -z $reporting ]]; then warn 'The last install was interrupted. Restoring the earlier copy first.'; fi
            undoing=1
            undo "$work"
            undoing=0
            undone=1
        else
            rm -rf "$work"
        fi
    done
    for work in "$appFolder"/.agenthelper-done.*(N/U); do
        if ! ours "$work"; then continue; fi
        if [[ -e $work/was-open ]]; then reopen=1; fi
        if [[ -d $work/next.app ]]; then undone=1; fi       # put back, then cut off again. A finished update has no copy left here
    done
    restart_if_needed
    if (( undone )); then ended 'Put the earlier version back after an install that was cut off.'; fi
}

# An app that was in use goes for good here, so it has to be just as it was. One that somebody has worked in stays.
clear_folder() {
    local app which=earlier
    for app in "$1"/old/*.app(DN) "$1"/{older,unused,removed,next}.app(DN); do
        if [[ ${app:t} == next.app ]]; then
            if [[ ! -e $1/stopping ]]; then continue; fi        # it was never in its place, and is perhaps only half copied
            which=new
        fi
        if verified "$app"; then continue; fi
        forget "$1"
        warn "The $which app was changed, so it was kept. It is at $app."
        return 0
    done
    rm -rf "$1"
}

# Clear what this and earlier runs made, unless a switch is still waiting to be put back.
tidy() {
    local work
    local -a left
    for work in {"$systemApps","$userApps"}/.agenthelper-new.*/switching(N.U); do
        if ours "${work:h}"; then return 0; fi
    done
    for work in {"$systemApps","$userApps"}/.agenthelper-(new|out|done).*(N/U) "$data"/.saved-copy.*(N/U) {"${plist:h}","${link:h}"}/.agenthelper.*(N/U); do
        if ours "$work"; then
            clear_folder "$work"
        elif ! half_made "$work" || ! rmdir "$work" 2>/dev/null; then
            warn "Left $work alone. This installer has no record of making it."
        fi
    done
    rm -f "$record"
}
