#!/bin/zsh
# Says pass or fail for each thing that matters on a Mac before a switch to another version, after the start, and after going back.
# It only reads. It prints no names, addresses, chat text or values of settings, and ends with 1 if anything failed.
set -euo pipefail
usage='Usage: tools/check-mac.sh before|started|back [--on SSH-NAME] [--app APP] [--saved FOLDER]
  before     the version to be replaced is well, and nothing is under way
  started    the new version runs, and kept what was there
  back       the same after a return to the earlier version
  --on       look at another Mac over SSH
  --app      the copy that is about to be installed (before), or that has to be the installed one now (started, back)
  --saved    a folder on that Mac with private copies of config.json and helper.sqlite from before the switch, to compare with'
# Sent to another Mac, this comes right after the text of service.sh.
if [[ -z ${functions[select_app]:-} ]]; then
    cd "${0:A:h:h}"
    source packaging/service.sh
fi
path=(/usr/bin /bin /usr/sbin /sbin $path)
moment=${1:-}
[[ $moment == (before|started|back) ]] || { warn "$usage"; exit 2; }
shift
host='' candidate='' wanted='' saved='' team=''
while (( $# )); do
    [[ $# -ge 2 && -n $2 ]] || { warn "$usage"; exit 2; }
    case $1 in
        --on) [[ $2 =~ $sshName ]] || { warn 'Give one SSH host name after --on.'; exit 2; }; host=$2 ;;
        --app) candidate=${2:a} ;;
        --hash) [[ $2 =~ '^[0-9a-f]{40,64}$' ]] || { warn "$usage"; exit 2; }; wanted=$2 ;;      # what --app comes down to on another Mac
        --team) [[ $2 =~ '^[A-Z0-9]+$' ]] || { warn "$usage"; exit 2; }; team=$2 ;;                # and who signed it
        --saved) saved=$2; [[ $saved == /* ]] || { warn 'Give the whole path after --saved.'; exit 2; } ;;
        *) warn "$usage"; exit 2 ;;
    esac
    shift 2
done
if [[ -n $candidate ]]; then
    wanted=$(seal "$candidate") || { warn 'The copy after --app is not whole, or its signature does not hold. Build it again.'; exit 1; }
    wanted=${wanted##* }
    team=$(team_of "$candidate") || team=''
    if [[ -n $team ]] && ! is_from_team "$candidate" "$team"; then team=''; fi
fi
if [[ -n $host ]]; then
    args=("$moment")
    if [[ -n $wanted ]]; then args+=(--hash "$wanted"); fi
    if [[ -n $team ]]; then args+=(--team "$team"); fi
    if [[ -n $saved ]]; then args+=(--saved "$saved"); fi
    text="$(<packaging/service.sh)"$'\n'"$(<tools/check-mac.sh)"
    code=0
    within 900 ssh -o 'KexAlgorithms=^mlkem768x25519-sha256,sntrup761x25519-sha512' -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=10 -o ServerAliveCountMax=3 -o ForwardAgent=no -o ClearAllForwardings=yes "$host" \
        "/bin/zsh -fc ${(qq)text} check-mac ${(j: :)${(@qq)args}}" </dev/null || code=$?
    if (( code == 255 || code == 124 )); then warn 'FAIL  That Mac did not answer over SSH, so nothing is known about it. Check that it is awake.'; exit 1; fi
    exit $code
fi

settleSeconds=${settleSeconds:-20}      # between two looks at the same process
factsSeconds=${factsSeconds:-80}        # the facts file is written at least once a minute
passes=0
fails=0
pass() { print -r -- "pass  $1"; passes+=1; }
wrong() { print -r -- "FAIL  $1${2:+ $2}"; fails+=1; }
typeset -gi passes fails
# check WHAT FIX COMMAND…: in a shell of its own, because the installer's functions end the script they are in. What tools say stays hidden.
check() { if ( "${@:3}" ) >/dev/null 2>&1; then pass "$1"; else wrong "$1: no." "$2"; fi; }
not() { ! "$@"; }

# --- This Mac and the installed app
new_enough() { local v=$(sw_vers -productVersion); [[ ${v%%.*} == <26-> && $(uname -m) == arm64 ]]; }
at_home() { [[ $UID != 0 && -z ${AGENTHELPER_HOME+x} && -z $(launchd getenv AGENTHELPER_HOME 2>/dev/null) ]]; }
has_tools() { whence -p jq && whence -p sqlite3 && whence -p codesign; }
check 'macOS 26 or later on Apple silicon' 'Update this Mac first.' new_enough
check 'The usual home folder is in use' 'Unset AGENTHELPER_HOME, and do not run this as root.' at_home
check 'The tools this needs are here' 'jq, sqlite3 and codesign come with macOS 26.' has_tools
check 'Somebody is signed in at the desktop' 'Sign in there first.' launchd print "$domain"

found=()
for item in "$systemApps/"$^names "$userApps/"$^names; do if exists "$item"; then found+=("$item"); fi; done
installed=${found[1]:-}
used=$(plutil -extract ProgramArguments.0 raw "$plist" 2>/dev/null) || used=''
for item in $found; do if [[ $used == "$item"/Contents/MacOS/agent-helperd ]]; then installed=$item; fi; done      # of two, the one whose helper is meant to run
if (( $#found == 1 )); then pass 'One app is installed'; else wrong "One app is installed: there are $#found." 'Keep one of them, and look in both Applications folders.'; fi
appFolder=${installed:+${installed:h}}
appFolder=${appFolder:-$userApps}
use_app "${installed:-$appFolder/$name}"

leads_here() { [[ -L $1 ]] && read_link "$1" && [[ $REPLY == "$cli" ]]; }
whole_job() { [[ -f $plist && ! -L $plist && $(plutil -convert json -o - -- "$plist" | jq -Sc .) == "$(job_json "$helper")" ]]; }
no_leftovers() {
    local -a left
    left=({"$systemApps","$userApps"}/.agenthelper-*(N) {"${plist:h}","${link:h}"}/.agenthelper.*(N) "$data"/.saved-copy.*(N) "$restartMark"(N) "$removing"(N))
    (( ! $#left ))
}
allowed() { local all; all=$(launchd print-disabled "$domain") && ! print -r -- "$all" | grep -E "\"$label\" => (disabled|true)"; }
is_wanted() { local s; s=$(seal "$installed") && [[ ${s##* } == "$wanted" ]]; }
check 'The app is whole and its signatures hold' 'Do not go on with this copy.' verified "$installed"
# An app from before the second name has only the first, unless a later one was here.
if exists "${cli:h}/MacAgentHelper" || exists "$nameLink"; then check 'The MacAgentHelper link leads into that app' 'Look at ~/.local/bin/MacAgentHelper.' leads_here "$nameLink"; fi
check 'The agentbar link leads into that app' 'Look at ~/.local/bin/agentbar.' leads_here "$link"
check 'The login job is exactly the one we write, for that app' 'Look at the job file in Library/LaunchAgents.' whole_job
check 'No install or removal is unfinished' 'Do not install over it. Look at the hidden .agenthelper folders beside the app first.' no_leftovers
check 'macOS lets the helper start' 'Allow Mac Agent Helper in System Settings, General, Login Items & Extensions.' allowed
same_team() { (( anySigner )) || [[ -n $team && $(team_of "$installed") == "$team" ]]; }
if [[ -n $wanted && $moment == before ]]; then
    check 'The new copy is not installed yet' 'There is nothing to switch.' not is_wanted
    check 'The new copy is signed by the team that signed the installed one' 'The installer will refuse it. Build it on a Mac that has the certificate.' same_team
elif [[ -n $wanted ]]; then check 'The installed app is the copy that was meant' 'Another build is installed.' is_wanted; fi
other_build() { exists "$previous" && verified "$previous" && [[ $(build_of "$previous") != "$(build_of "$installed")" ]]; }
if [[ $moment == started ]]; then check 'The version before is kept and whole, so going back is possible' 'Do not go on without a copy to return to.' other_build
elif exists "$previous"; then check 'The saved earlier version is whole' 'Do not count on it for going back.' verified "$previous"; fi

# --- The helper
holds_lock() { local pid; pid=$(job_pid) && within $toolSeconds lsof -a -p "$pid" -Fn -- "$data/helper.lock" | grep '^n'; }
written() { stat -f %m "$data/facts.json" 2>/dev/null || print 0; }
answer=''
ask_again() { ask "$cli" --json snapshot me || true; answer=$REPLY; }
says() { print -r -- "$answer" | jq -e -s "length == 1 and (.[0] | $1)"; }
firstPid=$(job_pid) || firstPid=''
right_helper() { job_answers && right_build "$installed"; }        # the earlier helper goes on running when something only replaced the app
firstFacts=$(written)
check 'The helper runs from the installed app and answers itself' 'Look at the helper logs. A recorded answer does not count.' right_helper
check 'That helper holds the lock' 'Another helper may be running.' holds_lock
ask_again
check 'Its readings are live' 'Wait a minute and run this again.' says '.schema == "agentbar/1" and .outcome == "complete" and .error == null and .data.state == "live"'
mine() { local id=$(jq -er '.macID | strings | select(length > 0)' "$data/config.json") && [[ $(print -r -- "$answer" | jq -r .data.id) == "$id" ]]; }
check 'It answers with the ID in this Mac’s settings' 'Do not go on. Another Mac’s settings may have been copied here.' mine
one_menu() { local ids; local -a each; ids=$(open_copies "$installed") && each=(${(f)ids}) && (( $#each < 2 )); }      # a single number would be counted by its digits
check 'At most one menu bar app is open, from the installed copy' 'Quit the others.' one_menu

# --- Nothing under way
says_idle() { local rc=0; at_work "$installed" || rc=$?; (( rc == 1 )); }      # silence is not a no
check 'No copy, backup or move is running' 'Let it finish.' says_idle
check 'Every store is where it belongs, with no error' 'Look at MacAgentHelper show storage.' says 'all(.data.storage.stores[]?; (.phase == "original" or .phase == "switched") and .health == "ok")'
paused() { jq -e '.syncEnabled == false and .backupEnabled == false' "$data/config.json"; }
check 'Timed copying and backups are switched off for the switch' 'Note which were on, and switch them off until every Mac is done.' paused
if [[ $moment != started ]]; then
    check 'No job is keeping this Mac awake' 'Wait until it is done. A restart of the helper interrupts it.' says '(.data.awake.holds // []) | length == 0'
    check 'The VPN is off' 'It stops for a moment during a switch. Agents that need it have to be idle.' says '(.data.proxy.state // "off") | . == "off" or . == "not_configured"'
fi
short=$(print -r -- "$answer" | jq -r '[.data.drives[]? | select(.freeBytes == null or .freeBytes < (.keepFreeBytes // 0))] | length' 2>/dev/null) || short=''
if [[ $short == 0 ]]; then pass 'Every drive in use has its spare space'; else wrong "Every drive in use has its spare space: ${short:-unknown} without it." 'See MacAgentHelper show storage.'; fi

# --- The database. The helper has it open, so its shared memory is there and is only read. Nothing is created beside it.
database=$data/helper.sqlite
uri() { local p=${1//\%/%25}; p=${p//\?/%3f}; p=${p//\#/%23}; REPLY="file:${p//\'/%27}?$2"; }
sql() { local db; uri "$database" 'mode=ro&readonly_shm=1'; db=$REPLY; sqlite3 -readonly -bail -cmd '.timeout 5000' "$db" "$1" 2>/dev/null; }
# Table by table: this Mac's sqlite3 does not know how the helper cuts words, and would call a good search index damaged.
sound() {
    local table; local -a tables; tables=(${(f)"$(sql "SELECT name FROM sqlite_master WHERE type='table' AND sql NOT LIKE 'CREATE VIRTUAL%'")"})
    (( $#tables )) || return 1
    for table in $tables; do [[ $(sql "PRAGMA quick_check(\"$table\")") == ok ]] || return 1; done
    [[ -z $(sql 'PRAGMA foreign_key_check') ]]
}
check 'The database is sound' 'Do not go on. Keep a copy of it first.' sound
# A helper can answer as if all were well while one part of it stands still. So what is on the drive is compared with what it has read.
# New lines are read within minutes. The third newest chat is looked at, not the newest: some are never read, on purpose.
keeps_up() {
    local -a newest
    newest=(~/$2/**/*.jsonl(.Nom[1,3]))
    (( ! $#newest )) || (( $(stat -f %m -- $newest[-1]) - ${$(sql "SELECT CAST(max(modified) AS INTEGER) FROM $1 WHERE path GLOB '${HOME//\'/\'\'}/$2/*'"):-0} < 1200 ))
}
for tool in Claude Codex; do
    if [[ $tool == Claude ]]; then folder=.claude/projects; else folder=.codex/sessions; fi
    check "Tokens are counted up to the newest $tool chats" 'Counting stands still. Restart the helper, and look at MacAgentHelper show usage.' keeps_up usage_file $folder
    check "The history goes up to the newest $tool chats" 'Reading of chats stands still. Restart the helper.' keeps_up history_files $folder
done
recorded() { (( $(date +%s) - ${$(sql 'SELECT CAST(max(at) AS INTEGER) FROM sample'):-0} < 1200 )); }
check 'Readings were saved in the last 20 minutes' 'Recording may stand still. Look at the helper logs.' recorded
moving() { says '((.data.still // []) | length) == 0'; }
check 'No part of the helper stands still or is left off' 'Look at MacAgentHelper show.' moving
if [[ $moment == started ]]; then
    tables=(setup_choice setup_mark setup_history power_session power_change sync_copy usage_seen_limit)
    ready() { [[ $(sql "SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('${(j:',':)tables}')") == $#tables ]]; }
    check 'The new version has made its new tables' 'Wait two minutes and run this again.' ready
fi

# --- Compared with the copies from before the switch
if [[ -n $saved ]]; then
    changed=$(jq -r -n --slurpfile was "$saved/config.json" --slurpfile now "$data/config.json" --arg moment "$moment" '
        $was[0] as $w | $now[0] as $n | ($w | keys_unsorted) + (if $moment == "started" then [] else ($n | keys_unsorted) end) | unique[]
        | select($w[.] != $n[.]) | select(. != "syncEnabled" and . != "backupEnabled") | if test("^[A-Za-z0-9_]{1,40}$") then . else "another" end' 2>/dev/null) || changed='?'
    if [[ -z $changed ]]; then pass 'The settings are as they were'
    elif [[ $changed == '?' ]]; then wrong 'The settings are as they were: not known.' 'Look at config.json here and in the saved folder.'
    else wrong "The settings are as they were: ${(j:, :)${(f)changed}} differ." 'Compare them before going on.'; fi

    # The saved one is a finished copy, so nothing is needed beside it.
    both() { uri "$saved/helper.sqlite" 'mode=ro&immutable=1'; sql "ATTACH '$REPLY' AS prior; $1"; }
    finished() { [[ -f $saved/helper.sqlite && ! -s $saved/helper.sqlite-wal && $(both 'PRAGMA prior.quick_check') == ok ]]; }
    had() { [[ $(both "SELECT count(*) FROM prior.sqlite_master WHERE type='table' AND name='$1'") == 1 ]]; }
    kept() { [[ $(both "$1") == 0 ]]; }
    if ( finished ) >/dev/null 2>&1; then
        pass 'The saved database is a finished copy'
        if had history_runs; then check 'Every run found before is still there' 'Compare the lists of runs before going on.' kept 'SELECT count(*) FROM (SELECT id FROM prior.history_runs EXCEPT SELECT id FROM main.history_runs)'; fi
        if had history_verdicts; then check 'Every verdict is still there' 'Compare them before going on.' kept 'SELECT count(*) FROM (SELECT run,value,relay FROM prior.history_verdicts EXCEPT SELECT run,value,relay FROM main.history_verdicts)'; fi
        if had usage_copy; then check 'Every counted request is still there' 'Tokens may be missing. Do not go on.' kept 'SELECT count(*) FROM (SELECT key,mac FROM prior.usage_copy EXCEPT SELECT key,mac FROM main.usage_copy)'; fi
        if had usage_request; then
            total='SELECT total(new_input+cache_read+write_5m+write_1h+output) FROM'
            check 'Tokens of the days before are neither lost nor doubled' 'Compare the totals of one past day.' kept "WITH d(t) AS (SELECT (CAST(max(at) AS INTEGER)/86400)*86400 FROM prior.usage_request), a(n) AS ($total prior.usage_request,d WHERE at<t), b(n) AS ($total main.usage_request,d WHERE at<t) SELECT b.n < a.n*0.99 OR b.n > a.n*1.5 FROM a,b"
        fi
        if had usage_peer; then check 'Reading of the other Macs did not go backwards' 'Look at MacAgentHelper show usage on both Macs.' kept 'SELECT count(*) FROM prior.usage_peer p JOIN main.usage_peer n USING(mac) WHERE n.book=p.book AND n.cursor<p.cursor'; fi
        # A Mac that was in use before there were levels keeps what agents could do then.
        started_as() { [[ $(both "SELECT coalesce((SELECT v FROM main.kv WHERE k='setup.start'),'none') = coalesce((SELECT v FROM prior.kv WHERE k='setup.start'),$1)") == 1 ]]; }
        if [[ $moment == started ]]; then check 'What agents may do starts where it was' 'Look at MacAgentHelper access and choose it again.' started_as "'today'"; fi
    else
        wrong 'The saved database is a finished copy: no.' 'Make it with .backup in sqlite3, not by copying the file.'
    fi
    bad=("$data"/catalogue.json.bad-*(N.e['[[ $REPLY -nt $saved/config.json ]]']))
    if (( $#bad )); then wrong "The list of models could be read: $#bad set aside since." 'Look at catalogue.json before going on.'; else pass 'The list of models could be read'; fi
fi

# --- The other Macs, and agents
peers=$(jq -r '.peers[]?.id' "$data/config.json" 2>/dev/null) || peers=''
seen=("$(print -r -- "$answer" | jq -r '.data.id // empty' 2>/dev/null)")
n=0
for peer in ${(f)peers}; do
    n=$((n + 1))
    ask "$cli" --json snapshot me --on "$peer" || true
    id=$(print -r -- "$REPLY" | jq -er 'select(.outcome == "complete" and .error == null and .data.state == "live") | .data.id' 2>/dev/null) || id=''
    if [[ -z $id ]]; then wrong "Mac $n of ${#${(f)peers}} on the list gives a live answer: no." 'Check that it is awake, then run this again.'
    elif [[ $id != "$peer" || -n ${seen[(re)$id]:-} ]]; then wrong "Mac $n of ${#${(f)peers}} on the list is the one that was meant: no." 'Do not go on. Two names may lead to one Mac.'
    else pass "Mac $n of ${#${(f)peers}} on the list gives a live answer of its own"; fi
    seen+=("$id")
done
hook=$HOME/.local/share/agentbar/hook.sh
in_time() { local t=$EPOCHREALTIME; [[ -x $hook ]] && "$hook" && (( EPOCHREALTIME - t < 2 )); }
if exists "$hook"; then check 'The line for new agent sessions comes within 2 seconds' 'Look at the hook. A slow one holds up every new session.' in_time; fi

# --- The same helper a while later
if (( settleSeconds > SECONDS )); then sleep $((settleSeconds - SECONDS)); fi
still() { [[ -n $firstPid && $(job_pid) == "$firstPid" ]] && right_helper; }
check "The same helper is still running after $settleSeconds seconds" 'It may be restarting over and over. Look at the helper logs.' still
while (( SECONDS < factsSeconds )) && [[ $(written) == "$firstFacts" ]]; do sleep 1; done
moved() { (( $(written) > firstFacts )); }
check 'The recording for sandboxed agents moves on' 'Look at the helper logs.' moved

if (( fails )); then
    print -r -- "$fails failed, $passes passed. Do not go on until every line passes."
    exit 1
fi
print -r -- "All $passes passed."
if [[ -z $saved && $moment != before ]]; then print "Nothing was compared with the time before the switch. Give --saved for that."; fi
