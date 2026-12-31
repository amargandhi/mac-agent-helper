#!/bin/zsh
set -euo pipefail
# Appended to the temporary copy of service.sh only.
if [[ ${ZSH_ARGZERO:t} == bundle.sh ]]; then return 0; fi
[[ -n ${TEST_ROOT:-} && $HOME == "$TEST_ROOT"/mac-* && -d $HOME ]] || exit 75
systemApps=$HOME/Shared
userApps=$HOME/Applications
replySeconds=2
stopSeconds=0
idleSeconds=1
askSeconds=${ASK_SECONDS:-60}         # a busy Mac may be slow to start a program that is fine
toolSeconds=${TOOL_SECONDS:-60}
jobSeconds=${JOB_SECONDS:-60}
lookSeconds=${LOOK_SECONDS:-60}
socketBytes=${SOCKET_BYTES:-1000}      # test homes have long paths, and nothing here opens a socket

# Test builds have no certificate, so who signed them is not asked. SIGNERS: ask it all the same, of the real codesign (real),
# or go by what is written in the app itself (pretend): the files team, team-of-NAME for one program in it, and released.
if [[ -z ${SIGNERS:-} ]]; then anySigner=1; fi
codesign() {
    local item=${@[-1]} notes said team
    notes=${item%%.app/*}
    notes=${notes%.app}.app/Contents/Resources
    if [[ ${SIGNERS:-} != pretend ]]; then command codesign "$@"; return; fi
    case "$*" in
        '-d --verbose=2 '*)
            said=$(command codesign "$@" 2>&1) || return 1
            if [[ -f $notes/team ]]; then said=${said/TeamIdentifier=not set/TeamIdentifier=$(<"$notes/team")}; fi
            print -ru2 -- "$said" ;;
        *'subject.OU] = "'*)
            command codesign --verify --strict "$item" || return 1
            team="$*"
            team=${team##*subject.OU\] = \"}
            team=${team%%\"*}
            said=$notes/team
            if [[ -f $notes/team-of-${item:t} ]]; then said=$notes/team-of-${item:t}; fi
            [[ -f $said && $(<"$said") == "$team" ]] ;;
        *'and notarized'*) command codesign --verify --deep --strict "$item" && [[ -f $notes/released ]] ;;
        *) command codesign "$@" ;;
    esac
}

# Pull the plug just before the chosen step, by number or name, or let something else arrive then (BEFORE, ARRIVAL).
typeset -gi steps=0
step() {
    steps+=1
    if [[ ${STOP_AT:-} == ($steps|${1:-none}) ]]; then kill -9 $$; fi
    if [[ ${BEFORE:-} == ($steps|${1:-none}) ]]; then print x >> "$HOME/arrived"; eval "$ARRIVAL"; fi
}
for tool in mv rm cp ln link mkdir ditto touch; do
    functions[$tool]="step; command $tool \"\$@\""
done

# MV_FAILS: moving away an entry with that name fails, once for each run of the script.
functions[real_mv]=$functions[mv]
mv() { if [[ -n ${MV_FAILS:-} && ${1:t} == "$MV_FAILS" ]]; then MV_FAILS=''; return 1; fi; real_mv "$@"; }

# HANG_JOB: launchctl with that word never comes back, once. bootout has done its work by then, the others have done nothing.
job_hangs() { [[ ${HANG_JOB:-} == "$1" && ! -e $HOME/hung-job ]]; }
launchctl() {
    print -r -- "$1" >> "$HOME/asked"
    if [[ $1 != bootout ]] && job_hangs "$1"; then command touch "$HOME/hung-job"; exec /bin/sleep 600; fi
    if [[ $1 == print && $(grep -c '^print$' "$HOME/asked") == ${PRINT_FAILS_AT:-none} ]]; then return 5; fi
    case "$1 $2" in
        "print $domain") return 0 ;;
        "getenv AGENTHELPER_HOME") return 0 ;;
        "print-disabled $domain") print "\t\"$label\" => ${DISABLED:-enabled}" ;;
        "print $domain/$label")
            [[ -f $HOME/running ]] || return 113
            # A job that is loaded but has no process prints no number. RESTARTS: a new process every time.
            if [[ $(<"$HOME/running") != none ]]; then
                print "\tpid = $(( ${RESTARTS:-0} ? 900000 + $(grep -c '^print$' "$HOME/asked") : 999999 ))"
            fi ;;
        "bootout $domain/$label")
            step
            print bootout >> "$HOME/events"
            command rm "$HOME/running"
            if job_hangs bootout; then command touch "$HOME/hung-job"; exec /bin/sleep 600; fi ;;
        "bootstrap $domain")
            [[ $3 == "$plist" && -f $plist && -x $helper ]] || return 1
            step bootstrap
            print bootstrap >> "$HOME/events"
            [[ -z ${NO_START:-} ]] || return 5
            print -r -- "${JOB_RUNS:-$helper}" > "$HOME/running" ;;
        *) return 64 ;;
    esac
}
# Numbers no real process has belong to the pretend job.
ps() { if [[ ${5:-} == 9????? ]]; then cat "$HOME/running"; else command ps "$@"; fi; }
# OTHER_ANSWERS: another process has the socket, and its answers are complete.
lsof() { if [[ $3 != 9????? ]]; then command lsof "$@"; elif [[ -z ${OTHER_ANSWERS:-} ]]; then print "n$data/s"; fi; }
# A named moment that is not counted: the earlier app has been saved, and nothing has been switched.
functions[real_write]=$functions[write_agent]
write_agent() { if [[ ${BEFORE:-} == saved ]]; then eval "$ARRIVAL"; fi; real_write "$@"; }
# FACTS_MOVE: the helper writes its recording while somebody waits.
sleep() { if [[ -n ${FACTS_MOVE:-} ]]; then command touch "$data/facts.json"; fi; command sleep "$@"; }
functions[real_wait]=$functions[wait_for_agent]
wait_for_agent() { step reply; real_wait "$@"; }
functions[real_retire]=$functions[retire]
retire() { step retire; real_retire "$@"; }
# Answers a comparison of the installed copy with the new one as asked.
diff() { if [[ -n ${DIFF_SAYS:-} && $2 == "$installed" && $3 == */next.app ]]; then return $DIFF_SAYS; fi; command diff "$@"; }
pgrep() { if [[ -n ${PGREP_SAYS:-} ]]; then return $PGREP_SAYS; fi; command pgrep "$@"; }
# The pretend tools count their steps, so they run here and not beside this script. HANG_OPEN: it never comes back.
# There is a second reason: zsh forgets what a function in the background answered while a script is on its way out. The real tools are programs, and their answer is kept.
functions[real_within]=$functions[within]
within() { if [[ $2 == open && -z ${HANG_OPEN:-} ]] || [[ $2 == lsof ]] || { [[ $2 == launchctl ]] && ! job_hangs "$3"; }; then shift; "$@"; else real_within "$@"; fi; }
open() { step; if [[ -n ${HANG_OPEN:-} ]]; then exec sleep 600; fi; [[ -z ${NO_OPEN:-} && $1 == -n && $2 == "$app" && -d $app ]] && print -r -- "open${5:+ $5}" >> "$HOME/events"; }
df() { if [[ -n ${FULL:-} ]]; then print 'Filesystem 1024-blocks Used Available\n/dev/disk1 100 99 1'; else command df "$@"; fi; }
# Check the transport arguments, then make the same transfer entirely locally. The other Mac is this same pretend home.
remotePath=/tmp/agenthelper.abcdefgh
ssh() {
    [[ $# == 16 && "$1 $2 $3 $4 $5 $6 $7 $8 $9 ${10} ${11} ${12} ${13} ${14}" == '-o KexAlgorithms=^mlkem768x25519-sha256,sntrup761x25519-sha512 -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=10 -o ServerAliveCountMax=3 -o ForwardAgent=no -o ClearAllForwardings=yes' ]] || return 64
    shift 6       # the name and the command stand at 9 and 10 below
    print -r -- "$9" >> "$HOME/called"
    if [[ -n ${HANG_SSH:-} ]]; then exec /bin/sleep 600; fi
    [[ $9 == ${~${ANSWERS:-test-mac}} ]] || return 255          # a pattern, for several names
    case $10 in
        '/bin/zsh -fc '*' check-mac '*) command /bin/zsh -fc "$10" ;;
        *'mktemp -d /tmp/agenthelper.XXXXXXXX'*)
            command mkdir "$HOME/incoming"
            local id=${(M)${=IDS:-}:#$9=*}        # IDS: which Mac each name leads to, as NAME=ID
            print -- "os 26.1 arm64\nid ${${id#*=}:-ANOTHER-MAC}\ndesktop\ntools\nfree 99999999\n${REMOTE_SAYS:-build 1}\nfolder $remotePath" ;;
        "rm -rf -- $remotePath") command rm -rf "$HOME/incoming" ;;
        "/bin/zsh -f '$remotePath/"*"/install/deploy.sh '$remotePath/"*"; rm -rf -- $remotePath; exit \$code")
            local code=0
            # Run from the pretend home so its name never becomes part of the shell command.
            (cd -- "$HOME" && /bin/zsh -fc "${10//$remotePath/incoming}") || code=$?
            return ${DROPPED:-$code} ;;
        *) return 64 ;;
    esac
}
rsync() {
    [[ $# == 6 && $1 == -a && $2 == --timeout=30 && $3 == -e &&
        $4 == 'ssh -o KexAlgorithms=^mlkem768x25519-sha256,sntrup761x25519-sha512 -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=10 -o ServerAliveCountMax=3 -o ForwardAgent=no -o ClearAllForwardings=yes' &&
        $5 == "$sourceApp" && $6 == "$host:$remotePath/" ]] || return 64
    [[ -z ${SEND_FAILS:-} ]] || return 30
    /usr/bin/rsync -a "$5" "$HOME/incoming/"
}
