#!/bin/zsh
# Compile on another Mac so this one stays usable. usage: tools/rbuild.sh <ssh-name> <name> build|test [swift args]
# One folder per name on that Mac, AgentHelperBuild/<name>, so the next build is quick. Nothing there is ever deleted but this run's own transfer.
set -euo pipefail
usage() { print -u2 'Give a host, a plain job name and build or test.'; exit 2; }
(( $# >= 3 )) || usage
h=$1; n=$2; what=$3; shift 3; cd "${0:A:h:h}"
# The job name becomes a folder, so it must never lead anywhere else.
[[ $h =~ '^[A-Za-z0-9_][A-Za-z0-9_.@-]*$' && $n =~ '^[A-Za-z0-9_][A-Za-z0-9_-]*$' && ( $what == build || $what == test ) ]] || usage
source tools/inputs.sh
list_inputs || exit 1

work=$(mktemp -d "${TMPDIR:-/tmp}/rbuild.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
print -rl -- $inputs > "$work/list"
shasum -a 256 -- $inputs > "$work/manifest"

sshArgs=(-o BatchMode=yes -o ConnectTimeout=10)
run=$(ssh "${sshArgs[@]}" "$h" "for d in AgentHelperBuild AgentHelperBuild/$n AgentHelperBuild/$n/src; do [ ! -L \$d ] && mkdir -p \$d || exit 1; done; mktemp -d AgentHelperBuild/$n/run.XXXXXXXX") ||
    { print -u2 "Could not prepare the build folder on $h."; exit 1; }
[[ $run =~ "^AgentHelperBuild/$n/run\\.[A-Za-z0-9]{8}\$" ]] || { print -u2 "Build stopped. $h gave an unexpected folder name."; exit 1; }
rsync -az -e "ssh ${sshArgs[*]}" --files-from="$work/list" ./ "$h:$run/src/"
rsync -az -e "ssh ${sshArgs[*]}" "$work/manifest" "$h:$run/manifest"

# Runs there. Files are compared by content, and a changed one gets a new time, so Swift never keeps an old build of it.
there='
set -eu
stop() { print -u2 -r -- "$1"; rm -rf -- "$run"; exit 1; }
cd -- ~/AgentHelperBuild/"$1" || exit 1
run=$2; shift 2
zmodload zsh/system
: >> .lock
zsystem flock -t 0 -f lock .lock || stop "Another build is using this name. Wait for it, or choose another name."
(cd "$run/src" && shasum -a 256 -c --status ../manifest) || stop "The files did not arrive whole. Try again."
listed=(${(f)"$(cut -c67- "$run/manifest")"})
found=(src/**/*(DN.) src/**/*(DN@))
found=("${(@)found#src/}")
for f in "${(@)found:|listed}"; do
    aside=set-aside/${run#run.}/$f
    mkdir -p "${aside:h}"
    mv -n "src/$f" "$aside"
done
# A file about to be replaced is kept as well, unless it is just what an earlier run sent.
replaced=$PWD/set-aside/${run#run.}
rsync -rlpc --backup --backup-dir="$replaced" "$run/src/" src/
(cd src && shasum -a 256 -c --status "../$run/manifest") || stop "The source folder differs from what was sent. Choose another name."
if [[ -f sent && -d $replaced ]]; then
    for f in "${(@)listed}"; do
        [[ -f $replaced/$f ]] || continue
        sum=$(shasum -a 256 < "$replaced/$f")
        if grep -qxF -- "${sum%% *}  $f" sent; then rm -- "$replaced/$f"; fi
    done
    find "$replaced" -type d -empty -delete
fi
mv -f "$run/manifest" sent
rm -rf -- "$run"
if [[ $1 == test ]]; then
    # A test opens windows. While macOS there cannot answer about permissions, the first window stops its screen, and after 40 seconds macOS ends the whole
    # sign-in with everything in it, the installed helper as well. That was 27 December 2026 on the mini. sandboxd shows it: 3 threads usually, 64 and more then.
    # With nobody signed in nothing can be lost.
    if launchctl print gui/$UID > /dev/null 2>&1; then
        waiting=$(ps -M -p "$(pgrep -x sandboxd | head -1)" 2>/dev/null | tail -n +2 | wc -l) || waiting=0
        waiting=${waiting// /}
        if (( waiting >= 24 )); then print -u2 "No tests were run. macOS on this Mac is stuck on permissions ($waiting waiting), and a test could end its sign-in. Answer the permission question on its screen, or restart it. Building still works."; exit 75; fi
    fi
    export AGENTHELPER_HOME=$(mktemp -d "$PWD/home.XXXXXXXX")
    trap "rm -rf -- ${(q)AGENTHELPER_HOME}" EXIT
fi
cd src
code=0
swift "$1" --scratch-path ../out -j 4 "${@:2}" > ../last.log 2>&1 < /dev/null || code=$?
grep -E "Test run with|recorded an issue|error:|warning: unre" ../last.log | sort -u | cut -c1-300 || true
tail -3 ../last.log | cut -c1-300
print "exit $code"
exit $code
'
args=("$n" "${run:t}" "$what" "$@")
# The exit is on the same line because zsh reads a script as it goes: one edited during a long build must not carry on into the new text.
ssh "${sshArgs[@]}" "$h" "/bin/zsh -fc ${(qq)there} rbuild ${(j: :)${(@qq)args}}"; exit
