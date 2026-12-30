#!/bin/zsh
# tools/rbuild.sh with a pretend Mac: stand-ins for ssh, rsync and swift, and a home folder that is thrown away.
set -euo pipefail
cd "${0:A:h:h:h}"
root=$(mktemp -d "${TMPDIR:-/tmp}/rbuild-test.XXXXXXXX"); root=${root:A}
trap 'rm -rf "$root"' EXIT
export FAR=$root/far HERE=$root/here
mkdir -p "$root/bin" "$FAR" "$HERE"/{tools,Sources/One,Tests/OneTests}
bad() { print -u2 "rbuild: $1"; [[ -f $root/out ]] && cat "$root/out" >&2; exit 1; }

cat > "$root/bin/ssh" <<'S'
#!/bin/zsh -f
[[ "$1 $2 $3 $4" == '-o BatchMode=yes -o ConnectTimeout=10' && $5 == test-mac && $# == 6 ]] || exit 64
print -r -- ssh >> "$FAR/../calls"
cd "$FAR" && HOME=$FAR exec /bin/zsh -fc "$6"
S
cat > "$root/bin/rsync" <<'S'
#!/bin/zsh -f
if [[ $PWD == "$HERE" && $1 != --server ]]; then
    [[ "$*" == *'-e ssh -o BatchMode=yes -o ConnectTimeout=10 '* && "$*" != *--delete* ]] || exit 64
    [[ -z ${SPOIL:-} || $argv[-1] != */src/ ]] || { /usr/bin/rsync "${@[1,-2]}" "$FAR/${argv[-1]#test-mac:}"; print spoilt >> "$FAR/${argv[-1]#test-mac:}Sources/One/a.swift"; exit; }
    argv[-1]=$FAR/${argv[-1]#test-mac:}
fi
[[ "$*" != *test-mac* ]] || exit 64
exec /usr/bin/rsync "$@"
S
cat > "$root/bin/swift" <<'S'
#!/bin/zsh -f
[[ $PWD == "$FAR"/AgentHelperBuild/*/src ]] || exit 64
print -rl -- "$#" "$@" > "$FAR/args"
cat Sources/One/a.swift > "$FAR/saw"
stat -f %m Sources/One/a.swift > "$FAR/time"
print -r -- "${AGENTHELPER_HOME:-none}" > "$FAR/home"
print 'Build complete'
exit ${SWIFT_EXIT:-0}
S
# A Mac with nobody signed in, until a check says otherwise.
print '#!/bin/zsh -f\n[[ -n ${SIGNED_IN:-} ]]' > "$root/bin/launchctl"
print '#!/bin/zsh -f\nprint 4242' > "$root/bin/pgrep"
print '#!/bin/zsh -f\n[[ "$*" == "-M -p 4242" ]] || exit 64\nprint USER; repeat ${WAITING:-3} print thread' > "$root/bin/ps"
chmod +x "$root"/bin/*
export PATH=$root/bin:/usr/bin:/bin:/usr/sbin:/sbin TMPDIR=$root
for tool in ssh rsync swift; do
    [[ $(whence -p $tool) == "$root/bin/$tool" ]] || bad "the stand-in for $tool is not the one that would run"
done

cp tools/{rbuild,inputs}.sh "$HERE/tools/"
source tools/inputs.sh
for f in $agentFiles; do mkdir -p "$HERE/packaging/agent/${f:h}"; print dummy > "$HERE/packaging/agent/$f"; done
print '// package' > "$HERE/Package.swift"
# Whatever the list names today, a file or a folder with one file in it.
for f in $testInputs; do
    if [[ -d $f ]]; then f+=/plain.svg; fi
    mkdir -p "$HERE/${f:h}"
    print '<svg/>' > "$HERE/$f"
done
print private > "$HERE/docs/plan.md"
print 'let x = 1' > "$HERE/Sources/One/a.swift"
print 'let t = 1' > "$HERE/Sources/One/TokenUsage.swift"
print '// test' > "$HERE/Tests/OneTests/t.swift"
print private > "$HERE/private.txt"
print private > "$HERE/packaging/agent/settings.json"
touch -t 202601010000 "$HERE"/Sources/One/*.swift
go() { code=0; "$HERE/tools/rbuild.sh" "$@" > "$root/out" 2>&1 || code=$?; }

# 1. Names that lead elsewhere never reach the other Mac.
for args in "test-mac .. build" "test-mac ../src build" "test-mac a/b build" "test-mac -x build" "-oX job build" "test-mac job clean" "test-mac job"; do
    go ${=args}; (( code == 2 )) || bad "accepted: $args"
done
go test-mac '' build; (( code == 2 )) || bad 'accepted an empty name'
[[ ! -e $root/calls ]] || bad 'a refused name still connected'

# 8. Only the listed files travel.
go test-mac job build
(( code == 0 )) || bad 'an ordinary build failed'
sent=$(cd "$FAR/AgentHelperBuild/job/src" && find . -type f | sort)
[[ $sent == *TokenUsage.swift* && $sent == *ThirdPartyNotices.md* && $sent == *menubar/plain.svg* && $sent == *REVIEW-DATA.md* && $sent != *plan.md* && $sent != *private.txt* && $sent != */settings.json* && $sent != */tools/* ]] || bad "sent the wrong files: $sent"
[[ $(<"$FAR/home") == none ]] || bad 'a build does not need a home folder'

# 1. A change of the same size and time is built, and an unchanged file keeps its time so the next build is quick.
kept=$(stat -f %m "$FAR/AgentHelperBuild/job/src/Tests/OneTests/t.swift")
before=$(<"$FAR/time")
print 'let x = 2' > "$HERE/Sources/One/a.swift"
touch -t 202601010000 "$HERE/Sources/One/a.swift"
print mine > "$FAR/AgentHelperBuild/job/src/notes.txt"
print mine > "$FAR/AgentHelperBuild/job/src/Sources/One/old.swift"
print mine > "$FAR/AgentHelperBuild/job/src/Sources/One/new.swift"       # and the same name arrives from here
print 'let n = 1' > "$HERE/Sources/One/new.swift"
sleep 1.1
go test-mac job build
[[ $(<"$FAR/saw") == 'let x = 2' ]] || bad 'the old source was built'
(( $(<"$FAR/time") > before )) || bad 'Swift could take the changed file for the old one'
[[ $(stat -f %m "$FAR/AgentHelperBuild/job/src/Tests/OneTests/t.swift") == "$kept" ]] || bad 'an unchanged file was sent as new'
[[ ! -e $FAR/AgentHelperBuild/job/src/Sources/One/old.swift ]] || bad 'a file that is no longer in the source was built'
(( $(cat "$FAR"/AgentHelperBuild/job/set-aside/*/{notes.txt,Sources/One/old.swift} | grep -c mine) == 2 )) || bad 'files there were not kept'
[[ $(<"$FAR/AgentHelperBuild/job/src/Sources/One/new.swift") == 'let n = 1' && $(cat "$FAR"/AgentHelperBuild/job/set-aside/*/Sources/One/new.swift) == mine ]] || bad 'a draft with the name of a new source file was lost'
[[ -z $(print -r "$FAR"/AgentHelperBuild/job/set-aside/*/Sources/One/a.swift(N)) ]] || bad 'kept a copy of what an earlier run sent'
print edited > "$FAR/AgentHelperBuild/job/src/Sources/One/new.swift"
go test-mac job build
[[ $(cat "$FAR"/AgentHelperBuild/job/set-aside/*/Sources/One/new.swift | sort -u) == $'edited\nmine' && $(<"$FAR/AgentHelperBuild/job/src/Sources/One/new.swift") == 'let n = 1' ]] || bad 'a file edited there was lost'
[[ -z $(print -r "$FAR"/AgentHelperBuild/job/{run,home}.*(N)) ]] || bad 'left its transfer behind'

# A file that a test needs and that would not arrive stops the build by name.
before=$(wc -l < "$root/calls")
print 'let f = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "docs/plan.md")' > "$HERE/Tests/OneTests/reads.swift"
go test-mac job build
(( code )) && grep -q 'docs/plan.md' "$root/out" || bad 'did not name a file that a test reads and that is not sent'
mv "$HERE/Tests/OneTests/reads.swift" "$root/held.swift"
mv "$HERE/docs/journeys/menubar/plain.svg" "$root/held.svg"
go test-mac job build
(( code )) && grep -q 'docs/journeys/menubar' "$root/out" || bad 'did not name an empty input folder'
mv "$root/held.svg" "$HERE/docs/journeys/menubar/plain.svg"
[[ $(wc -l < "$root/calls") == "$before" ]] || bad 'connected although a file was missing'

# Two names, two folders.
go test-mac second build
[[ -d $FAR/AgentHelperBuild/second/src && $code == 0 ]] || bad 'the second job had no folder of its own'

# 21. Every argument arrives as it was given.
go test-mac job test --filter 'One check' "it's" '' '*' 'a|b;$(id)'
[[ $(<"$FAR/args") == $'11\ntest\n--scratch-path\n../out\n-j\n4\n--filter\nOne check\nit\'s\n\n*\na|b;$(id)' ]] || bad "arguments changed: $(<"$FAR/args")"
[[ $(<"$FAR/home") == "$FAR"/AgentHelperBuild/job/home.* && ! -e $(<"$FAR/home") ]] || bad 'tests need a fresh home that goes afterwards'
SWIFT_EXIT=7 go test-mac job test
(( code == 7 )) || bad "Swift's exit was lost"

# Tests stay away from a signed-in Mac whose permissions are stuck, because the first window would end its sign-in. A build opens none.
rm "$FAR/saw"
SIGNED_IN=1 WAITING=67 go test-mac job test
(( code == 75 )) && grep -q 'stuck on permissions (67 waiting)' "$root/out" && [[ ! -e $FAR/saw ]] || bad 'ran tests on a Mac that is stuck on permissions'
SIGNED_IN=1 WAITING=67 go test-mac job build; (( code == 0 )) || bad 'a build waits for nobody'
SIGNED_IN=1 go test-mac job test; (( code == 0 )) || bad 'refused tests on a Mac that is well'
WAITING=67 go test-mac job test; (( code == 0 )) || bad 'refused tests with nobody signed in'

# A folder that leads elsewhere, a spoilt transfer, a link in the source: no build.
rm "$FAR/saw"
mkdir "$FAR/elsewhere"; ln -s ../elsewhere "$FAR/AgentHelperBuild/led"
go test-mac led build; (( code )) && [[ -z $(ls "$FAR/elsewhere") ]] || bad 'followed a link on the other Mac'
SPOIL=1 go test-mac job build; (( code )) || bad 'built a file that changed on the way'
ln -s a.swift "$HERE/Sources/One/link.swift"
go test-mac job build; (( code )) || bad 'sent a link'
rm "$HERE/Sources/One/link.swift" "$HERE/packaging/agent/hook.sh"
go test-mac job build; (( code )) && grep -q hook.sh "$root/out" || bad 'built without a file the app needs'
[[ ! -e $FAR/saw ]] || bad 'Swift ran after a refusal'
print 'Remote build checks passed.'
